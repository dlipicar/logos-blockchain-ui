// Comprehensive C++20 unit + C ABI contract test suite for `blockchain_ui_backend`
// (`logos-blockchain-ui` v2 on `logos-core-nim`, `placement: "sandbox"`, `permissions: []`).
//
// Covers:
//   1. The route request carries the generated `blockchain_module` v3 root and schema response. The
//      route's lease, retries and events: test_route_lease.cpp.
//   2. CSPRNG 16-byte `request_id` generation, `<state_dir>/pending_spends.cbor` persistence & reload
//      across restart, `"request-interrupted"` -> `uncertain: true` + banner + `poll_spend_status`
//      recovery ([G472] / [G763]); every answer that does not prove nothing was spent (timeout,
//      cancel, transport, module error, request-in-flight) is uncertain, never failed (I-4).
//   3. `[Owner Row 99 / G761]` `blend_join_as_core_node` `acknowledge_stake_lock_warning` guard.
//   4. `[G473]` `generate_key` / `add_placed_key` `pending_next_start_key_banner` latch.
//   5. `[Owner Row 95 / O4]` `refresh_claims`, `leader_claim`, `pow_claim`, `pow_start_mining`,
//      `pow_stop_mining`.
//   6. `[G758]` `Mode T2-Remote` & `NotAuthorised` read-only explorer degradation.
//   7. All 4 `CborListSource` models (`accounts`, `blocks`, `claims`, `pending_spends`) + live
//      `chain_progress_event`, `new_block_event`, `lib_event` handling.
//   8. Live `dlopen` C ABI contract verification on `libblockchain_ui_backend.{dylib,so}`.

#include "blockchain_client_iface.hpp"
#include "blockchain_module_client.hpp"
#include "blockchain_ui_backend.hpp"
#include "blockchain_ui_engine.hpp"
#include "intents_client_iface.hpp"
#include "intents_module_client.hpp"
#include "logos_blockchain_client.hpp"
#include "pending_spend_store.hpp"

#include <logos/sdk/abi.hpp>
#include <logos/sdk/cbor.hpp>
#include <logos/sdk/codec.hpp>

#include <dlfcn.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <iostream>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <variant>
#include <vector>

namespace {

int g_checks = 0;

#define CHECK(cond)                                                                      \
    do {                                                                                 \
        if (!(cond)) {                                                                   \
            std::cerr << "FAIL [" << __FILE__ << ":" << __LINE__ << "]: " #cond << "\n"; \
            std::abort();                                                                \
        }                                                                                \
        ++g_checks;                                                                      \
    } while (0)

template <class T>
concept HasFailureField = requires(T t) { t.failure; };

template <class Resp, class Fn>
void with_ok(const Resp& r, Fn&& fn) {
    std::visit(
        [&](const auto& arm) {
            if constexpr (!HasFailureField<std::decay_t<decltype(arm)>>) {
                fn(arm);
            } else {
                std::cerr << "Expected OK arm, got failure: " << arm.failure.code << " ("
                          << arm.failure.detail.value_or("") << ")\n";
                std::abort();
            }
        },
        r.arm);
}

template <class Resp>
::blockchain_ui::Failure get_failure(const Resp& r) {
    ::blockchain_ui::Failure out;
    std::visit(
        [&](const auto& arm) {
            if constexpr (HasFailureField<std::decay_t<decltype(arm)>>) {
                out = arm.failure;
            } else {
                std::cerr << "Expected failure arm, got OK\n";
                std::abort();
            }
        },
        r.arm);
    return out;
}

blockchain_ui_backend::Bytes32 make_bytes32(std::uint8_t v) {
    blockchain_ui_backend::Bytes32 b{};
    b.fill(v);
    return b;
}

class MockBlockchainClient final : public blockchain_ui_backend::IBlockchainClient {
public:
    using Bytes32 = blockchain_ui_backend::Bytes32;
    using RequestId16 = blockchain_ui_backend::RequestId16;
    using Unit = blockchain_ui_backend::Unit;
    template <class T>
    using R = blockchain_ui_backend::ClientResult<T>;

    blockchain_ui_backend::BlockchainEventSink sink;
    bool interrupt_next_transfer = false;
    bool refuse_spend_unauthorized = false;
    // The answer the next spend gets, whichever method it is.
    std::optional<blockchain_ui_backend::ClientError> fail_next_spend;
    R<Bytes32> take_spend_failure() {
        auto e = std::move(*fail_next_spend);
        fail_next_spend.reset();
        return R<Bytes32>::failure(e.code, e.detail, e.unauthorized, e.outcome_unknown);
    }
    bool mining = false;
    int blend_join_calls = 0;
    std::vector<RequestId16> seen_request_ids;
    std::map<RequestId16, blockchain_ui_backend::SpendStatusDto> spend_statuses;

    void set_event_sink(blockchain_ui_backend::BlockchainEventSink s) override { sink = std::move(s); }

    R<blockchain_ui_backend::NodeInfoDto> node_info() override {
        return R<blockchain_ui_backend::NodeInfoDto>::success(
            {"0.4.0", "445493b01", "logos-testnet-v0.4", "12D3KooWMockChainPeer"});
    }

    R<blockchain_ui_backend::CryptarchiaInfoDto> cryptarchia_info() override {
        return R<blockchain_ui_backend::CryptarchiaInfoDto>::success(
            {"online", make_bytes32(0xaa), make_bytes32(0xbb), 9007199254740999ULL, 123456ULL});
    }

    R<blockchain_ui_backend::NetworkInfoDto> network_info() override {
        return R<blockchain_ui_backend::NetworkInfoDto>::success({12u, 15u, 2u, 48u});
    }

    R<Bytes32> fork_digest() override { return R<Bytes32>::success(make_bytes32(0x55)); }

    R<blockchain_ui_backend::TimeInfoDto> time_info() override {
        return R<blockchain_ui_backend::TimeInfoDto>::success({1700000000LL, 9007199254741000ULL, 42u});
    }

    R<blockchain_ui_backend::DeploymentInfoDto> deployment_info() override {
        return R<blockchain_ui_backend::DeploymentInfoDto>::success({"logos-testnet-v0.4", 1700000000u, "0.4.0"});
    }

    R<blockchain_ui_backend::BlocksPageDto> blocks(std::uint64_t from_slot, std::uint64_t to_slot) override {
        blockchain_ui_backend::BlocksPageDto page;
        page.lib_slot = to_slot;
        blockchain_ui_backend::BlockSummaryDto b1;
        b1.slot = from_slot + 1u;
        b1.parent_id = make_bytes32(0x01);
        b1.leader_key = make_bytes32(0x02);
        b1.tx_total = 3u;
        page.blocks.push_back(b1);
        blockchain_ui_backend::BlockSummaryDto b2;
        b2.slot = from_slot + 2u;
        b2.parent_id = make_bytes32(0x03);
        b2.leader_key = make_bytes32(0x04);
        b2.tx_total = 1u;
        page.blocks.push_back(b2);
        return R<blockchain_ui_backend::BlocksPageDto>::success(std::move(page));
    }

    R<blockchain_ui_backend::BlockSummaryDto> block(const Bytes32& header_id) override {
        blockchain_ui_backend::BlockSummaryDto b;
        b.found = true;
        b.header_id = header_id;
        b.parent_id = make_bytes32(0x10);
        b.slot = 500u;
        b.body_root = make_bytes32(0x20);
        b.leader_key = make_bytes32(0x30);
        b.tx_total = 2u;
        b.uncles_total = 0u;
        return R<blockchain_ui_backend::BlockSummaryDto>::success(std::move(b));
    }

    R<blockchain_ui_backend::TransactionSummaryDto> transaction(const Bytes32&) override {
        blockchain_ui_backend::TransactionSummaryDto t;
        t.found = true;
        t.fork_digest = make_bytes32(0x55);
        t.ops_total = 2u;
        t.op_kinds = {"transfer", "leader-claim"};
        return R<blockchain_ui_backend::TransactionSummaryDto>::success(std::move(t));
    }

    R<blockchain_ui_backend::BlockEventsDto> block_events(const Bytes32&) override {
        blockchain_ui_backend::BlockEventsDto e;
        e.found = true;
        e.events.push_back({"leader-reward-claimed", "amount=5000000000"});
        return R<blockchain_ui_backend::BlockEventsDto>::success(std::move(e));
    }

    R<std::vector<Bytes32>> known_addresses() override {
        return R<std::vector<Bytes32>>::success({make_bytes32(0x11), make_bytes32(0x22)});
    }

    R<blockchain_ui_backend::BalanceDto> balance(const Bytes32& address, const std::optional<Bytes32>&) override {
        // Test > 2^53 uint64 balances for decimal string precision (§1A.5)!
        const std::uint64_t val = (address[0] == 0x11) ? 10000000000000000001ULL : 2500000000ULL;
        return R<blockchain_ui_backend::BalanceDto>::success({true, make_bytes32(0xaa), val});
    }

    R<blockchain_ui_backend::WalletNotesDto> wallet_notes(const Bytes32&, const std::optional<Bytes32>&) override {
        blockchain_ui_backend::WalletNotesDto d;
        d.found = true;
        d.tip = make_bytes32(0xaa);
        d.notes.push_back({make_bytes32(0x77), 5000000000ULL});
        return R<blockchain_ui_backend::WalletNotesDto>::success(std::move(d));
    }

    R<Bytes32> transfer_funds(const RequestId16& request_id,
                              const std::optional<Bytes32>&,
                              const Bytes32&,
                              const std::vector<Bytes32>&,
                              const Bytes32&,
                              std::uint64_t) override {
        seen_request_ids.push_back(request_id);
        if (fail_next_spend) return take_spend_failure();
        if (refuse_spend_unauthorized) {
            return R<Bytes32>::failure("not-authorised", "spend grant missing", true);
        }
        if (interrupt_next_transfer) {
            interrupt_next_transfer = false;
            blockchain_ui_backend::SpendStatusDto st;
            st.status = "included";
            st.tx_hash = make_bytes32(0xee);
            st.header_id = make_bytes32(0xef);
            st.slot = 999u;
            spend_statuses[request_id] = st;
            return R<Bytes32>::failure("request-interrupted", "node process restarted mid-spend");
        }
        blockchain_ui_backend::SpendStatusDto st;
        st.status = "submitted";
        st.tx_hash = make_bytes32(0xcc);
        spend_statuses[request_id] = st;
        return R<Bytes32>::success(make_bytes32(0xcc));
    }

    R<blockchain_ui_backend::SpendStatusDto> spend_status(const RequestId16& request_id) override {
        auto it = spend_statuses.find(request_id);
        if (it == spend_statuses.end()) {
            blockchain_ui_backend::SpendStatusDto u;
            u.status = "unknown";
            return R<blockchain_ui_backend::SpendStatusDto>::success(std::move(u));
        }
        return R<blockchain_ui_backend::SpendStatusDto>::success(it->second);
    }

    R<blockchain_ui_backend::KeyResultDto> generate_key(const std::string& title, const std::string&) override {
        return R<blockchain_ui_backend::KeyResultDto>::success({title, make_bytes32(0x91), "next-start"});
    }

    R<blockchain_ui_backend::KeyResultDto> add_placed_key(const std::string& title, const std::string&) override {
        return R<blockchain_ui_backend::KeyResultDto>::success({title, make_bytes32(0x92), "next-start"});
    }

    R<blockchain_ui_backend::LeaderAgedNotesDto> leader_aged_notes(const std::optional<Bytes32>&) override {
        blockchain_ui_backend::LeaderAgedNotesDto d;
        d.tip = make_bytes32(0xaa);
        d.notes.push_back({make_bytes32(0x31), 3000000000ULL, make_bytes32(0x11)});
        d.total_value = 3000000000ULL;
        return R<blockchain_ui_backend::LeaderAgedNotesDto>::success(std::move(d));
    }

    R<blockchain_ui_backend::ClaimableVouchersDto> claimable_vouchers(const std::optional<Bytes32>&) override {
        blockchain_ui_backend::ClaimableVouchersDto d;
        d.tip = make_bytes32(0xaa);
        d.vouchers.push_back({make_bytes32(0x41), make_bytes32(0x42)});
        d.reward_amount = 1000000000ULL;
        d.total_claimable = 1000000000ULL;
        return R<blockchain_ui_backend::ClaimableVouchersDto>::success(std::move(d));
    }

    R<blockchain_ui_backend::PowStatusDto> pow_status() override {
        return R<blockchain_ui_backend::PowStatusDto>::success({mining, true, true});
    }

    R<blockchain_ui_backend::PowClaimableRewardsDto> pow_claimable_rewards() override {
        return R<blockchain_ui_backend::PowClaimableRewardsDto>::success({2u, {120u, 240u}});
    }

    R<Bytes32> leader_claim(const RequestId16& request_id) override {
        seen_request_ids.push_back(request_id);
        if (fail_next_spend) return take_spend_failure();
        return R<Bytes32>::success(make_bytes32(0xdd));
    }

    R<Bytes32> pow_claim(const RequestId16& request_id, const std::optional<Bytes32>&) override {
        seen_request_ids.push_back(request_id);
        if (fail_next_spend) return take_spend_failure();
        return R<Bytes32>::success(make_bytes32(0xde));
    }

    R<Unit> pow_start_mining() override {
        mining = true;
        return R<Unit>::success({});
    }

    R<Unit> pow_stop_mining() override {
        mining = false;
        return R<Unit>::success({});
    }

    R<blockchain_ui_backend::BlendRequirementsDto> blend_requirements() override {
        return R<blockchain_ui_backend::BlendRequirementsDto>::success({10000000000ULL, 2u, 4u, 8u, 32u});
    }

    R<blockchain_ui_backend::BlendRewardsDto> blend_rewards() override {
        return R<blockchain_ui_backend::BlendRewardsDto>::success({make_bytes32(0x81), 500000000ULL});
    }

    R<blockchain_ui_backend::BlendStatusDto> blend_status() override {
        return R<blockchain_ui_backend::BlendStatusDto>::success({"not-declared", 42u, false, 0u});
    }

    R<blockchain_ui_backend::BlendInfoDto> blend_info() override {
        return R<blockchain_ui_backend::BlendInfoDto>::success({"12D3KooWBlendNode", false});
    }

    R<blockchain_ui_backend::ParticipationDataDto> participation_data() override {
        return R<blockchain_ui_backend::ParticipationDataDto>::success(
            {make_bytes32(0x82), make_bytes32(0x83), make_bytes32(0x84)});
    }

    R<Bytes32> blend_join_as_core_node(const RequestId16& request_id,
                                       const std::string&,
                                       const std::optional<Bytes32>&) override {
        ++blend_join_calls;
        seen_request_ids.push_back(request_id);
        if (fail_next_spend) return take_spend_failure();
        return R<Bytes32>::success(make_bytes32(0xf1));
    }
};

void test_route_request_is_generated() {
    std::cout << "[1/5] The blockchain_module & intents_module route requests come from generated clients...\n";
    using ::logos::client::BlockchainModuleClient;
    using ::logos::client::IntentsModuleClient;
    const ::logos::sdk::RouteRequest req = BlockchainModuleClient::route_request();
    // The root is the described document's, never one typed here.
    CHECK(req.contract_root == ::logos::sdk::gen::doc_blockchain::document.root);
    CHECK(req.contract_root == BlockchainModuleClient::contract_root);
    CHECK(req.schema_cbor.size() == BlockchainModuleClient::schema_response.size());
    CHECK(std::equal(req.schema_cbor.begin(), req.schema_cbor.end(), BlockchainModuleClient::schema_response.begin()));
    CHECK(req.cardinality == ::logos::sdk::RouteCardinality::Single);
    CHECK(req.request_key.empty());  // `open_route` makes a fresh one (G339)

    const ::logos::sdk::RouteRequest ireq = IntentsModuleClient::route_request();
    CHECK(ireq.contract_root == ::logos::sdk::gen::doc_intents::document.root);
    CHECK(ireq.contract_root == IntentsModuleClient::contract_root);
    CHECK(ireq.schema_cbor.size() == IntentsModuleClient::schema_response.size());
    CHECK(std::equal(ireq.schema_cbor.begin(), ireq.schema_cbor.end(), IntentsModuleClient::schema_response.begin()));
    CHECK(ireq.cardinality == ::logos::sdk::RouteCardinality::Single);
    CHECK(ireq.request_key.empty());
}

void test_engine_and_spend_idempotency() {
    std::cout << "[2/4] Testing BlockchainUiEngine (explorer, accounts, CSPRNG spend idempotency, G761, G473, PoW, G758)...\n";
    using namespace blockchain_ui_backend;

    const auto tmp_dir = std::filesystem::temp_directory_path() / "lcn_blockchain_ui_test_state";
    std::filesystem::remove_all(tmp_dir);
    std::filesystem::create_directories(tmp_dir);

    auto mock = std::make_shared<MockBlockchainClient>();
    int acc_deltas = 0, blk_deltas = 0, clm_deltas = 0, sp_deltas = 0, chain_evs = 0;

    EngineCallbacks cb;
    cb.on_chain_event = [&](const auto&) { ++chain_evs; };
    cb.on_accounts_delta = [&](std::string_view ev_id, std::span<const std::uint8_t> bytes) -> ::logos::sdk::Result<void> {
        CHECK(ev_id == "blockchain_ui.accounts_delta_event");
        auto dec = ::logos::sdk::cbor::decode(bytes);
        CHECK(dec && dec->kind() == ::logos::sdk::cbor::Kind::Map);
        ++acc_deltas;
        return {};
    };
    cb.on_blocks_delta = [&](std::string_view ev_id, std::span<const std::uint8_t> bytes) -> ::logos::sdk::Result<void> {
        CHECK(ev_id == "blockchain_ui.blocks_delta_event");
        auto dec = ::logos::sdk::cbor::decode(bytes);
        CHECK(dec && dec->kind() == ::logos::sdk::cbor::Kind::Map);
        ++blk_deltas;
        return {};
    };
    cb.on_claims_delta = [&](std::string_view ev_id, std::span<const std::uint8_t> bytes) -> ::logos::sdk::Result<void> {
        CHECK(ev_id == "blockchain_ui.claims_delta_event");
        auto dec = ::logos::sdk::cbor::decode(bytes);
        CHECK(dec && dec->kind() == ::logos::sdk::cbor::Kind::Map);
        ++clm_deltas;
        return {};
    };
    cb.on_pending_spends_delta =
        [&](std::string_view ev_id, std::span<const std::uint8_t> bytes) -> ::logos::sdk::Result<void> {
        CHECK(ev_id == "blockchain_ui.pending_spends_delta_event");
        auto dec = ::logos::sdk::cbor::decode(bytes);
        CHECK(dec && dec->kind() == ::logos::sdk::cbor::Kind::Map);
        ++sp_deltas;
        return {};
    };

    BlockchainUiEngine engine(mock, cb, tmp_dir.string());

    // 1. Overview & Explorer + live chain events
    with_ok(engine.refresh_overview(), [](const auto& ok) {
        CHECK(ok.chain_id == "logos-testnet-v0.4");
        CHECK(ok.sync_mode == ::blockchain_ui::Sync_mode::Online);
        CHECK(ok.tip_slot == "9007199254740999");  // > 2^53 preserved as exact decimal string!
        CHECK(ok.peers_total == 12u);
        CHECK(ok.current_epoch == 42u);
    });

    with_ok(engine.load_blocks({100u, 110u}), [](const auto& ok) {
        CHECK(ok.loaded_total == 2u);
        CHECK(ok.lib_slot == "110");
    });
    CHECK(engine.blocks_snapshot({}).total == 2u);
    CHECK(blk_deltas >= 1);

    mock->sink.on_chain_progress({make_bytes32(0xc1), make_bytes32(0xc0), 115u, 4u,
                                  make_bytes32(0xc1), 115u, make_bytes32(0xb0), 110u});
    mock->sink.on_new_block({make_bytes32(0xc2), make_bytes32(0xc1), 116u, {make_bytes32(0x01)}});
    mock->sink.on_lib({make_bytes32(0xc1), 123457u});
    CHECK(chain_evs == 3);
    CHECK(engine.blocks_snapshot({}).total == 4u);
    CHECK(engine.get_view_state().lib_height == "123457");

    with_ok(engine.get_block({BlockchainUiEngine::bytes_to_hex(make_bytes32(0xc1).data(), 32u)}),
            [](const auto& ok) { CHECK(ok.found && ok.tx_total == 2u); });
    with_ok(engine.get_transaction({BlockchainUiEngine::bytes_to_hex(make_bytes32(0x01).data(), 32u)}),
            [](const auto& ok) { CHECK(ok.found && ok.ops_total == 2u); });
    with_ok(engine.get_block_events({BlockchainUiEngine::bytes_to_hex(make_bytes32(0xc1).data(), 32u)}),
            [](const auto& ok) { CHECK(ok.found && ok.events.size() == 1u); });

    // 2. Accounts (> 2^53 decimal sum precision)
    with_ok(engine.refresh_accounts(), [](const auto& ok) {
        CHECK(ok.accounts_total == 2u);
        CHECK(ok.total_balance_lepta == "10000000002500000001");
    });
    CHECK(engine.accounts_snapshot({}).total == 2u);
    CHECK(acc_deltas >= 1);

    // 3. [G472]/[G763] Spend Idempotency: CSPRNG 16-byte request_id + persistence + request-interrupted recovery
    const std::string pk1 = BlockchainUiEngine::bytes_to_hex(make_bytes32(0x11).data(), 32u);
    const std::string pk2 = BlockchainUiEngine::bytes_to_hex(make_bytes32(0x22).data(), 32u);

    mock->interrupt_next_transfer = true;
    std::string interrupted_req_id;
    {
        ::blockchain_ui::Transfer_funds_request treq;
        treq.change_public_key_hex = pk1;
        treq.funding_public_keys_hex = {pk1};
        treq.recipient_public_key_hex = pk2;
        treq.amount_lepta = "1500000000";
        with_ok(engine.transfer_funds(treq), [&](const auto& ok) {
            CHECK(ok.uncertain == true);
            CHECK(ok.request_id_hex.size() == 32u);
            CHECK(ok.warning_message.has_value() && *ok.warning_message == kUncertainSpendWarning);
            interrupted_req_id = ok.request_id_hex;
        });
    }
    CHECK(engine.get_view_state().uncertain_spend_banner == true);
    CHECK(std::filesystem::exists(tmp_dir / "pending_spends.cbor"));
    CHECK(sp_deltas >= 2);

    // Verify reload from `<state_dir>/pending_spends.cbor` in a brand-new engine instance!
    {
        BlockchainUiEngine reloaded(mock, {}, tmp_dir.string());
        const auto snap = reloaded.pending_spends_snapshot({});
        CHECK(snap.total == 1u);
        CHECK(snap.rows[0].request_id_hex == interrupted_req_id);
        CHECK(snap.rows[0].uncertain == true);
        CHECK(snap.rows[0].warning_message == kUncertainSpendWarning);
        CHECK(reloaded.get_view_state().uncertain_spend_banner == true);

        // Poll spend_status -> resolves to "included" and clears uncertain banner!
        with_ok(reloaded.poll_spend_status({interrupted_req_id}), [&](const auto& ok) {
            CHECK(ok.status == "included");
            CHECK(ok.uncertain == false);
            CHECK(ok.slot.has_value() && *ok.slot == "999");
        });
        CHECK(reloaded.get_view_state().uncertain_spend_banner == false);
    }

    // Normal transfer generates a distinct CSPRNG request_id
    {
        ::blockchain_ui::Transfer_funds_request treq;
        treq.change_public_key_hex = pk1;
        treq.funding_public_keys_hex = {pk1};
        treq.recipient_public_key_hex = pk2;
        treq.amount_lepta = "100";
        with_ok(engine.transfer_funds(treq), [&](const auto& ok) {
            CHECK(ok.uncertain == false);
            CHECK(ok.request_id_hex != interrupted_req_id);
            CHECK(ok.tx_hash_hex.has_value());
        });
    }

    // 4. [G473] Key generation & placed key banner latch
    CHECK(engine.get_view_state().pending_next_start_key_banner == false);
    {
        ::blockchain_ui::Generate_key_request greq;
        greq.title = "wallet_2";
        greq.key_type = ::blockchain_ui::Key_type::Zk;
        with_ok(engine.generate_key(greq), [](const auto& ok) {
            CHECK(ok.title == "wallet_2");
            CHECK(ok.applies == "next-start");
            CHECK(ok.banner_message == kNextStartKeyBannerMessage);
        });
    }
    CHECK(engine.get_view_state().pending_next_start_key_banner == true);
    CHECK(engine.dismiss_next_start_key_banner().pending_next_start_key_banner == false);
    {
        ::blockchain_ui::Add_placed_key_request preq;
        preq.title = "sign_1";
        preq.key_type = ::blockchain_ui::Key_type::Ed25519;
        with_ok(engine.add_placed_key(preq), [](const auto& ok) {
            CHECK(ok.applies == "next-start");
        });
    }
    CHECK(engine.get_view_state().pending_next_start_key_banner == true);

    // 5. [Owner Row 95 / O4] Claims & PoW v3 start/stop mining
    with_ok(engine.refresh_claims(), [](const auto& ok) {
        CHECK(ok.vouchers_total == 1u);
        CHECK(ok.pow_claimable_tickets == "2");
        CHECK(ok.pow_mining_active == false);
    });
    CHECK(engine.claims_snapshot({}).total == 4u);  // 1 aged note + 1 voucher + 2 PoW tickets
    CHECK(clm_deltas >= 1);

    with_ok(engine.pow_start_mining(), [](const auto& ok) { CHECK(ok.mining == true); });
    CHECK(engine.get_view_state().pow_mining_active == true);
    with_ok(engine.pow_stop_mining(), [](const auto& ok) { CHECK(ok.mining == false); });
    CHECK(engine.get_view_state().pow_mining_active == false);
    with_ok(engine.leader_claim(), [](const auto& ok) { CHECK(!ok.uncertain && ok.tx_hash_hex.has_value()); });
    with_ok(engine.pow_claim({std::nullopt}), [](const auto& ok) { CHECK(!ok.uncertain && ok.tx_hash_hex.has_value()); });

    // 6. [Owner Row 99 / G761] Blend stake-lock acknowledgement guard
    with_ok(engine.refresh_blend(), [](const auto& ok) {
        CHECK(ok.minimum_stake_lepta == "10000000000");
        CHECK(ok.declaration_state == "not-declared");
    });
    {
        ::blockchain_ui::Blend_join_as_core_node_request breq;
        breq.locator = "/ip4/1.2.3.4/udp/3000/quic-v1";
        breq.acknowledge_stake_lock_warning = false;
        auto f = get_failure(engine.blend_join_as_core_node(breq));
        CHECK(f.code == "stake-lock-not-acknowledged");
        CHECK(mock->blend_join_calls == 0);  // NEVER called blockchain_module!
    }
    {
        ::blockchain_ui::Blend_join_as_core_node_request breq;
        breq.locator = "/ip4/1.2.3.4/udp/3000/quic-v1";
        breq.acknowledge_stake_lock_warning = true;
        with_ok(engine.blend_join_as_core_node(breq), [](const auto& ok) {
            CHECK(!ok.uncertain && ok.declaration_id_hex.has_value());
        });
        CHECK(mock->blend_join_calls == 1);
    }

    // 7. [G758] Mode T2-Remote graceful degradation to read-only explorer mode
    const auto rm = engine.set_remote_mode({true});
    CHECK(rm.remote_mode && !rm.can_spend && !rm.can_manage_keys && !rm.can_pow_mine);
    CHECK(get_failure(engine.pow_start_mining()).code == "not-authorised");
    {
        ::blockchain_ui::Generate_key_request greq;
        greq.title = "k";
        greq.key_type = ::blockchain_ui::Key_type::Zk;
        CHECK(get_failure(engine.generate_key(greq)).code == "not-authorised");
    }
    {
        ::blockchain_ui::Transfer_funds_request treq;
        treq.change_public_key_hex = pk1;
        treq.funding_public_keys_hex = {pk1};
        treq.recipient_public_key_hex = pk2;
        treq.amount_lepta = "10";
        CHECK(get_failure(engine.transfer_funds(treq)).code == "not-authorised");
    }
    // Read-only explorer still works in remote_mode!
    with_ok(engine.refresh_overview(), [](const auto& ok) { CHECK(ok.peers_total == 12u); });

    std::filesystem::remove_all(tmp_dir);
}

// [G472]/[G763] I-4: an answer that does not prove that nothing was spent is uncertain, never
// failed, for every spend method; the user is told to check the status, not to pay again.
void test_uncertain_spend_answers() {
    std::cout << "[2b/4] Testing uncertain spend answers (timeout, cancel, transport, module error, G472)...\n";
    using namespace blockchain_ui_backend;
    using ::logos::sdk::ErrorCode;

    // The client's classification of SDK-level failures (INTERFACE l.2024-2026).
    CHECK(sdk_failure_outcome_unknown(ErrorCode::Timeout));
    CHECK(sdk_failure_outcome_unknown(ErrorCode::Cancelled));
    CHECK(sdk_failure_outcome_unknown(ErrorCode::Transport));
    CHECK(sdk_failure_outcome_unknown(ErrorCode::Module));
    CHECK(!sdk_failure_outcome_unknown(ErrorCode::NotReady));
    CHECK(!sdk_failure_outcome_unknown(ErrorCode::NotAuthorised));
    CHECK(!sdk_failure_outcome_unknown(ErrorCode::InvalidParams));
    CHECK(!sdk_failure_outcome_unknown(ErrorCode::MethodNotFound));
    CHECK(!sdk_failure_outcome_unknown(ErrorCode::VersionMismatch));

    const auto tmp_dir = std::filesystem::temp_directory_path() / "lcn_blockchain_ui_uncertain_test";
    std::filesystem::remove_all(tmp_dir);
    std::filesystem::create_directories(tmp_dir);

    auto mock = std::make_shared<MockBlockchainClient>();
    BlockchainUiEngine engine(mock, {}, tmp_dir.string());

    const std::string pk1 = BlockchainUiEngine::bytes_to_hex(make_bytes32(0x11).data(), 32u);
    const std::string pk2 = BlockchainUiEngine::bytes_to_hex(make_bytes32(0x22).data(), 32u);

    // Each spend method, answered with `err`: returns (uncertain, failure code or "").
    struct Outcome {
        bool ok = false;
        bool uncertain = false;
        std::string request_id_hex;
        std::string failure_code;
    };
    auto run = [&](int method, const ClientError& err) {
        mock->fail_next_spend = err;
        Outcome o;
        auto take = [&](const auto& resp) {
            std::visit(
                [&](const auto& arm) {
                    if constexpr (HasFailureField<std::decay_t<decltype(arm)>>) {
                        o.failure_code = arm.failure.code;
                    } else {
                        o.ok = true;
                        o.uncertain = arm.uncertain;
                        o.request_id_hex = arm.request_id_hex;
                        if (arm.uncertain) CHECK(arm.warning_message.has_value());
                    }
                },
                resp.arm);
        };
        switch (method) {
            case 0: {
                ::blockchain_ui::Transfer_funds_request treq;
                treq.change_public_key_hex = pk1;
                treq.funding_public_keys_hex = {pk1};
                treq.recipient_public_key_hex = pk2;
                treq.amount_lepta = "700";
                take(engine.transfer_funds(treq));
                break;
            }
            case 1: take(engine.leader_claim()); break;
            case 2: take(engine.pow_claim({std::nullopt})); break;
            default: {
                ::blockchain_ui::Blend_join_as_core_node_request breq;
                breq.locator = "/ip4/1.2.3.4/udp/3000/quic-v1";
                breq.acknowledge_stake_lock_warning = true;
                take(engine.blend_join_as_core_node(breq));
                break;
            }
        }
        CHECK(!mock->fail_next_spend.has_value());  // the method reached the module
        return o;
    };
    auto row_for = [&](const std::string& rid) {
        const auto snap = engine.pending_spends_snapshot({});
        for (const auto& r : snap.rows) {
            if (r.request_id_hex == rid) return r;
        }
        std::cerr << "no pending row for " << rid << "\n";
        std::abort();
    };

    const std::vector<ClientError> uncertain_answers{
        {"timed-out", "blockchain_module call timed out", false, true},
        {"cancelled", "module shutting down", false, true},
        {"transport", "session lost", false, true},
        {"module-error", "handler failed", false, true},
        {"request-interrupted", "the node restarted mid-spend", false, false},
        {"request-in-flight", "the same id is still running", false, false},
    };
    for (int method = 0; method < 4; ++method) {
        for (const auto& err : uncertain_answers) {
            const Outcome o = run(method, err);
            CHECK(o.ok);
            CHECK(o.uncertain);
            CHECK(o.failure_code.empty());
            const auto row = row_for(o.request_id_hex);
            CHECK(row.uncertain);
            CHECK(row.status == "interrupted");
            CHECK(row.status != "failed");
            CHECK(row.warning_message == kUncertainSpendWarning);
            CHECK(engine.get_view_state().uncertain_spend_banner);
        }
    }

    // A refusal that proves nothing was spent still fails, and the row says so. The module's own
    // `cancelled` (a `failed { code }` arm) is one of them; the SDK's CANCELLED is not.
    const std::vector<ClientError> failed_answers{
        {"spend-refused", "insufficient funds", false, false},
        {"cancelled", "cancelled before the library call", false, false},
        {"busy", "spend table full", false, false},
        {"request-id-reused", "another digest", false, false},
        {"not-ready", "route unavailable", false, false},
        {"invalid-argument", "bad request", false, false},
    };
    for (int method = 0; method < 4; ++method) {
        for (const auto& err : failed_answers) {
            const Outcome o = run(method, err);
            CHECK(!o.ok);
            CHECK(o.failure_code == err.code);
        }
    }
    {
        const auto snap = engine.pending_spends_snapshot({});
        std::size_t failed = 0;
        for (const auto& r : snap.rows) {
            if (r.status == "failed") {
                ++failed;
                CHECK(!r.uncertain);
            }
        }
        CHECK(failed == 4u * failed_answers.size());
    }

    // A timed-out transfer: the record survives a restart as uncertain, and a later `unknown`
    // from spend_status does not settle it (the module forgets finished records, G472).
    const Outcome timed_out = run(0, {"timed-out", "lost answer", false, true});
    CHECK(timed_out.ok && timed_out.uncertain);
    {
        BlockchainUiEngine reloaded(mock, {}, tmp_dir.string());
        bool found = false;
        for (const auto& r : reloaded.pending_spends_snapshot({}).rows) {
            if (r.request_id_hex == timed_out.request_id_hex) {
                found = true;
                CHECK(r.uncertain && r.status == "interrupted");
            }
        }
        CHECK(found);
        CHECK(reloaded.get_view_state().uncertain_spend_banner);
        with_ok(reloaded.poll_spend_status({timed_out.request_id_hex}), [](const auto& ok) {
            CHECK(ok.status == "unknown");
            CHECK(ok.uncertain);
            CHECK(ok.warning_message.has_value());
        });
        CHECK(reloaded.get_view_state().uncertain_spend_banner);
    }

    // The store is private and written through a synced copy: no `.tmp` is left behind.
    {
        const auto store = tmp_dir / "pending_spends.cbor";
        CHECK(std::filesystem::exists(store));
        CHECK(!std::filesystem::exists(tmp_dir / "pending_spends.cbor.tmp"));
        const auto perms = std::filesystem::status(store).permissions();
        CHECK((perms & (std::filesystem::perms::group_all | std::filesystem::perms::others_all)) ==
              std::filesystem::perms::none);
    }

    std::filesystem::remove_all(tmp_dir);
}

void test_csprng_uniqueness() {
    std::cout << "[3/5] Testing CSPRNG 16-byte request_id uniqueness...\n";
    auto id1 = blockchain_ui_backend::generate_csprng_request_id();
    auto id2 = blockchain_ui_backend::generate_csprng_request_id();
    CHECK(id1 != id2);
}

class MockIntentsClient final : public blockchain_ui_backend::IIntentsClient {
public:
    int calls = 0;
    bool fail = false;
    std::string fail_code = "not-authorised";
    std::string fail_detail = "intents grant missing";

    blockchain_ui_backend::ClientResult<blockchain_ui_backend::RestartIntentDto>
    invoke_restart_blockchain_intent() override {
        ++calls;
        if (fail) {
            return blockchain_ui_backend::ClientResult<blockchain_ui_backend::RestartIntentDto>::failure(
                fail_code, fail_detail, fail_code == "not-authorised");
        }
        return blockchain_ui_backend::ClientResult<blockchain_ui_backend::RestartIntentDto>::success(
            {"basecamp.apps.open", "intent-handle-42"});
    }
};

void test_restart_blockchain_intent_routing() {
    std::cout << "[4/5] Testing Q-B2-3 / B2-C5 restart_blockchain routing via intents_module...\n";
    auto mock_chain = std::make_shared<MockBlockchainClient>();
    auto mock_intents = std::make_shared<MockIntentsClient>();

    // 1. Local mode routes through intents_module (`basecamp.apps.open`) with zero Runtime Control authority.
    {
        blockchain_ui_backend::BlockchainUiEngine engine(mock_chain, {}, std::nullopt, mock_intents);
        auto resp = engine.request_restart_blockchain();
        with_ok(resp, [&](const auto& ok) {
            CHECK(ok.intent == "basecamp.apps.open");
            CHECK(ok.handle == "intent-handle-42");
            CHECK(ok.message.find("App Manager") != std::string::npos);
        });
        CHECK(mock_intents->calls == 1);

        // 2. Remote read-only mode refuses without touching intents_module ([G758]).
        (void)engine.set_remote_mode({true});
        auto remote_resp = engine.request_restart_blockchain();
        CHECK(get_failure(remote_resp).code == "remote-mode");
        CHECK(mock_intents->calls == 1);
    }

    // 3. Intents module failure degrades cleanly with actionable guidance.
    {
        mock_intents->fail = true;
        blockchain_ui_backend::BlockchainUiEngine engine(mock_chain, {}, std::nullopt, mock_intents);
        auto fail_resp = engine.request_restart_blockchain();
        const auto f = get_failure(fail_resp);
        CHECK(f.code == "not-authorised");
        CHECK(f.detail.has_value());
        CHECK(f.detail->find("App Manager") != std::string::npos);
    }

    // 4. Null intents client degrades cleanly with actionable guidance.
    {
        blockchain_ui_backend::BlockchainUiEngine engine(mock_chain, {}, std::nullopt, nullptr);
        auto unavail_resp = engine.request_restart_blockchain();
        const auto f = get_failure(unavail_resp);
        CHECK(f.code == "unavailable");
        CHECK(f.detail.has_value());
        CHECK(f.detail->find("App Manager") != std::string::npos);
    }
}

// --- C ABI dlopen contract harness ---

struct CabiHarness {
    static logos_result_t stub_call(const logos_runtime_control_binding_t*, const char*,
                                    const std::uint8_t*, std::size_t, std::uint8_t**, std::size_t*) {
        return logos_result_t{LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
    }
    static void stub_release_resp(const logos_runtime_control_binding_t*, std::uint8_t*, std::size_t) {}
    static logos_result_t stub_sub(const logos_runtime_control_binding_t*, const char*,
                                   logos_event_handler_t, void*, logos_subscription_id_t*) {
        return logos_result_t{LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
    }
    static logos_result_t stub_unsub(const logos_runtime_control_binding_t*, logos_subscription_id_t) {
        return logos_result_t{LOGOS_OK, nullptr, nullptr, 0};
    }
    static logos_result_t stub_mat(const logos_runtime_control_binding_t*, const char*,
                                   const std::uint8_t[32], const std::uint8_t*, std::size_t,
                                   logos_route_handle_t*) {
        return logos_result_t{LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
    }
    static logos_result_t stub_conn(const logos_runtime_control_binding_t*, const std::uint8_t*, std::size_t,
                                    const std::uint8_t[32], logos_runtime_control_binding_t*, std::uint64_t*) {
        return logos_result_t{LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
    }
    static void stub_rel(logos_runtime_control_binding_t*) {}
    static logos_result_t stub_prep(const logos_runtime_control_binding_t*, const char*,
                                    const std::uint8_t*, std::size_t,
                                    const logos_async_options_t*, const logos_async_callbacks_t*,
                                    logos_async_call_t*) {
        return logos_result_t{LOGOS_ERR_NOT_READY, nullptr, nullptr, 0};
    }
    static logos_result_t stub_obs(const logos_runtime_control_binding_t*,
                                   logos_subscription_end_handler_t, void*) {
        return logos_result_t{LOGOS_OK, nullptr, nullptr, 0};
    }
    static logos_result_t stub_caller(const logos_invocation_context_t*, logos_caller_view_t* out) {
        static const char kRt[] = "test-rt";
        static const char kMod[] = "basecamp_bridge";
        out->kind = LOGOS_CALLER_MODULE;
        out->value.module.runtime_instance_id =
            logos_utf8_view_t{reinterpret_cast<const std::uint8_t*>(kRt), sizeof(kRt) - 1u};
        out->value.module.module_instance_id =
            logos_utf8_view_t{reinterpret_cast<const std::uint8_t*>(kMod), sizeof(kMod) - 1u};
        return logos_result_t{LOGOS_OK, nullptr, nullptr, 0};
    }
    static bool stub_is_cancelled(const logos_invocation_context_t*) { return false; }
    static logos_result_t stub_inv_pub(const logos_invocation_context_t*, const char*,
                                       const std::uint8_t*, std::size_t) {
        return logos_result_t{LOGOS_OK, nullptr, nullptr, 0};
    }
    static const logos_invocation_context_t* stub_current(void* state) {
        return static_cast<const logos_invocation_context_t*>(state);
    }
    static logos_error_code_t stub_publish(void*, const char*, const std::uint8_t*, std::size_t) {
        return LOGOS_OK;
    }
};

void test_c_abi_dlopen_contract(const char* lib_path) {
    std::cout << "[4/4] Testing C ABI dlopen lifecycle & CBOR dispatch on " << lib_path << "...\n";
    void* handle = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        std::cerr << "dlopen failed: " << dlerror() << "\n";
        std::abort();
    }

    using InitFn = logos_result_t (*)(const logos_module_init_input_t*, void**);
    using DispatchFn = logos_result_t (*)(void*, const char*, const std::uint8_t*, std::size_t,
                                          std::uint8_t**, std::size_t*);
    using FreeFn = void (*)(void*, std::uint8_t*);
    using DestroyFn = void (*)(void*);

    auto fn_init = reinterpret_cast<InitFn>(dlsym(handle, "logos_blockchain_ui_backend_MODULE_init"));
    auto fn_dispatch = reinterpret_cast<DispatchFn>(dlsym(handle, "logos_blockchain_ui_backend_MODULE_dispatch"));
    auto fn_free = reinterpret_cast<FreeFn>(dlsym(handle, "logos_blockchain_ui_backend_MODULE_free"));
    auto fn_destroy = reinterpret_cast<DestroyFn>(dlsym(handle, "logos_blockchain_ui_backend_MODULE_destroy"));
    CHECK(fn_init && fn_dispatch && fn_free && fn_destroy);

    logos_runtime_control_vtable_t rc_vt{};
    rc_vt.abi_version = ::logos::sdk::kRuntimeControlVtableAbiVersion;
    rc_vt.struct_size = sizeof(rc_vt);
    std::memcpy(rc_vt.schema_root, ::logos::sdk::gen::desc_blockchain_ui_backend::expected_rc_schema_root.data(),
                sizeof(rc_vt.schema_root));
    rc_vt.call = &CabiHarness::stub_call;
    rc_vt.release_response = &CabiHarness::stub_release_resp;
    rc_vt.subscribe = &CabiHarness::stub_sub;
    rc_vt.unsubscribe = &CabiHarness::stub_unsub;
    rc_vt.materialize_route = &CabiHarness::stub_mat;
    rc_vt.connect_remote = &CabiHarness::stub_conn;
    rc_vt.release = &CabiHarness::stub_rel;
    rc_vt.prepare_call = &CabiHarness::stub_prep;
    rc_vt.observe_subscription_end = &CabiHarness::stub_obs;
    logos_runtime_control_binding_t rc_binding{&rc_vt, &rc_vt};

    logos_invocation_context_vtable_t inv_vt{};
    inv_vt.abi_version = ::logos::sdk::kInvocationContextAbiVersion;
    inv_vt.struct_size = sizeof(inv_vt);
    inv_vt.caller = &CabiHarness::stub_caller;
    inv_vt.is_cancelled = &CabiHarness::stub_is_cancelled;
    inv_vt.publish = &CabiHarness::stub_inv_pub;
    logos_invocation_context_t inv_ctx{&inv_vt, &inv_vt};

    logos_module_init_input_t init_in{};
    init_in.abi_version = ::logos::sdk::kModuleInitAbiVersion;
    init_in.struct_size = sizeof(init_in);
    init_in.runtime_control = &rc_binding;
    init_in.publish = &CabiHarness::stub_publish;
    init_in.invocation_access = logos_invocation_access_t{&inv_ctx, &CabiHarness::stub_current};

    void* inst = nullptr;
    CHECK(fn_init(&init_in, &inst).code == LOGOS_OK && inst != nullptr);

    const std::uint8_t empty_map[] = {0xa0};

    // 1. get_view_state + all 4 CborListSource snapshots
    for (const char* m : {"get_view_state", "accounts_snapshot", "blocks_snapshot",
                          "claims_snapshot", "pending_spends_snapshot"}) {
        std::uint8_t* out_ptr = nullptr;
        std::size_t out_len = 0;
        CHECK(fn_dispatch(inst, m, empty_map, sizeof(empty_map), &out_ptr, &out_len).code == LOGOS_OK);
        fn_free(inst, out_ptr);
    }

    // 2. [G761] Blend stake-lock guard enforced over C ABI
    {
        ::blockchain_ui::Blend_join_as_core_node_request breq;
        breq.locator = "/ip4/127.0.0.1/udp/3000/quic-v1";
        breq.acknowledge_stake_lock_warning = false;
        auto enc = ::logos::sdk::encode(breq);
        CHECK(enc.has_value());
        std::uint8_t* out_ptr = nullptr;
        std::size_t out_len = 0;
        CHECK(fn_dispatch(inst, "blend_join_as_core_node", enc->data(), enc->size(), &out_ptr, &out_len).code ==
              LOGOS_OK);
        auto dec = ::logos::sdk::decode<::blockchain_ui::Blend_join_as_core_node_response>(std::span(out_ptr, out_len));
        CHECK(dec.has_value());
        CHECK(get_failure(*dec).code == "stake-lock-not-acknowledged");
        fn_free(inst, out_ptr);
    }

    // 3. [Q-B2-3 / B2-C5] request_restart_blockchain degrades cleanly without Runtime Control grant
    {
        std::uint8_t* out_ptr = nullptr;
        std::size_t out_len = 0;
        CHECK(fn_dispatch(inst, "request_restart_blockchain", empty_map, sizeof(empty_map), &out_ptr, &out_len).code ==
              LOGOS_OK);
        auto dec = ::logos::sdk::decode<::blockchain_ui::Request_restart_blockchain_response>(
            std::span(out_ptr, out_len));
        CHECK(dec.has_value());
        const auto f = get_failure(*dec);
        CHECK(!f.code.empty());
        CHECK(f.detail.has_value());
        CHECK(f.detail->find("App Manager") != std::string::npos);
        fn_free(inst, out_ptr);
    }

    fn_destroy(inst);
    dlclose(handle);
}

}  // namespace

int main(int argc, char** argv) {
    test_route_request_is_generated();
    test_engine_and_spend_idempotency();
    test_uncertain_spend_answers();
    test_csprng_uniqueness();
    test_restart_blockchain_intent_routing();
    if (argc >= 2) {
        test_c_abi_dlopen_contract(argv[1]);
    }
    std::cout << "BLOCKCHAIN_UI_BACKEND_TESTS_OK (" << g_checks << " checks passed)\n";
    return 0;
}
