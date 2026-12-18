// blockchain_ui_module.cpp — Qt-free C++20 Logos Core provider for `blockchain_ui_backend`.
//
// Runs inside `logos-module-host` under `placement: "sandbox"`, `permissions: []`.
// Consumes `blockchain_module` v3 (its root is the generated client's, described from
// `contracts/external/blockchain_module.cddl`), exposes 4 `CborListSource`
// models (`accounts`, `blocks`, `claims`, `pending_spends`), persists spend `request_id`s in
// `<state_dir>/pending_spends.cbor` ([G472]/[G763]), enforces [G761] Blend stake-lock warning,
// latches [G473] next-start key banner, and degrades cleanly in `remote_mode` ([G758]).

#include "blockchain_ui_backend.hpp"
#include "blockchain_ui_engine.hpp"
#include "logos_blockchain_client.hpp"
#include "logos_intents_client.hpp"

#include <memory>
#include <span>
#include <string_view>

namespace {

using namespace ::logos::sdk;
using ::blockchain_ui_backend::BlockchainUiEngine;
using ::blockchain_ui_backend::EngineCallbacks;
using ::blockchain_ui_backend::LogosBlockchainClient;
using ::blockchain_ui_backend::LogosIntentsClient;
using ::logos::module::BlockchainUiBackendBase;

class BlockchainUiBackendModule final : public BlockchainUiBackendBase {
public:
    explicit BlockchainUiBackendModule(const ModuleInit& init)
        : client_(std::make_shared<LogosBlockchainClient>(init.services)),
          intents_client_(std::make_shared<LogosIntentsClient>(init.services)),
          engine_(client_, make_callbacks(init.services), init.state_dir, intents_client_) {}

    void destroy() noexcept override {
        if (intents_client_) intents_client_->close();
        if (client_) client_->close();
    }

    Result<::blockchain_ui::Get_view_state_response> get_view_state(
        Invocation&, const ::blockchain_ui::Get_view_state_request&) override {
        return engine_.get_view_state();
    }

    Result<::blockchain_ui::Accounts_snapshot_response> accounts_snapshot(
        Invocation&, const ::blockchain_ui::Accounts_snapshot_request& req) override {
        return engine_.accounts_snapshot(req);
    }

    Result<::blockchain_ui::Blocks_snapshot_response> blocks_snapshot(
        Invocation&, const ::blockchain_ui::Blocks_snapshot_request& req) override {
        return engine_.blocks_snapshot(req);
    }

    Result<::blockchain_ui::Claims_snapshot_response> claims_snapshot(
        Invocation&, const ::blockchain_ui::Claims_snapshot_request& req) override {
        return engine_.claims_snapshot(req);
    }

    Result<::blockchain_ui::Pending_spends_snapshot_response> pending_spends_snapshot(
        Invocation&, const ::blockchain_ui::Pending_spends_snapshot_request& req) override {
        return engine_.pending_spends_snapshot(req);
    }

    Result<::blockchain_ui::Refresh_overview_response> refresh_overview(
        Invocation&, const ::blockchain_ui::Refresh_overview_request&) override {
        return engine_.refresh_overview();
    }

    Result<::blockchain_ui::Load_blocks_response> load_blocks(
        Invocation&, const ::blockchain_ui::Load_blocks_request& req) override {
        return engine_.load_blocks(req);
    }

    Result<::blockchain_ui::Clear_blocks_response> clear_blocks(
        Invocation&, const ::blockchain_ui::Clear_blocks_request&) override {
        return engine_.clear_blocks();
    }

    Result<::blockchain_ui::Get_block_response> get_block(
        Invocation&, const ::blockchain_ui::Get_block_request& req) override {
        return engine_.get_block(req);
    }

    Result<::blockchain_ui::Get_transaction_response> get_transaction(
        Invocation&, const ::blockchain_ui::Get_transaction_request& req) override {
        return engine_.get_transaction(req);
    }

    Result<::blockchain_ui::Get_block_events_response> get_block_events(
        Invocation&, const ::blockchain_ui::Get_block_events_request& req) override {
        return engine_.get_block_events(req);
    }

    Result<::blockchain_ui::Set_remote_mode_response> set_remote_mode(
        Invocation&, const ::blockchain_ui::Set_remote_mode_request& req) override {
        return engine_.set_remote_mode(req);
    }

    Result<::blockchain_ui::Refresh_accounts_response> refresh_accounts(
        Invocation&, const ::blockchain_ui::Refresh_accounts_request&) override {
        return engine_.refresh_accounts();
    }

    Result<::blockchain_ui::Get_wallet_notes_response> get_wallet_notes(
        Invocation&, const ::blockchain_ui::Get_wallet_notes_request& req) override {
        return engine_.get_wallet_notes(req);
    }

    Result<::blockchain_ui::Transfer_funds_response> transfer_funds(
        Invocation&, const ::blockchain_ui::Transfer_funds_request& req) override {
        return engine_.transfer_funds(req);
    }

    Result<::blockchain_ui::Poll_spend_status_response> poll_spend_status(
        Invocation&, const ::blockchain_ui::Poll_spend_status_request& req) override {
        return engine_.poll_spend_status(req);
    }

    Result<::blockchain_ui::Generate_key_response> generate_key(
        Invocation&, const ::blockchain_ui::Generate_key_request& req) override {
        return engine_.generate_key(req);
    }

    Result<::blockchain_ui::Add_placed_key_response> add_placed_key(
        Invocation&, const ::blockchain_ui::Add_placed_key_request& req) override {
        return engine_.add_placed_key(req);
    }

    Result<::blockchain_ui::Dismiss_next_start_key_banner_response> dismiss_next_start_key_banner(
        Invocation&, const ::blockchain_ui::Dismiss_next_start_key_banner_request&) override {
        return engine_.dismiss_next_start_key_banner();
    }

    Result<::blockchain_ui::Refresh_claims_response> refresh_claims(
        Invocation&, const ::blockchain_ui::Refresh_claims_request&) override {
        return engine_.refresh_claims();
    }

    Result<::blockchain_ui::Leader_claim_response> leader_claim(
        Invocation&, const ::blockchain_ui::Leader_claim_request&) override {
        return engine_.leader_claim();
    }

    Result<::blockchain_ui::Pow_claim_response> pow_claim(
        Invocation&, const ::blockchain_ui::Pow_claim_request& req) override {
        return engine_.pow_claim(req);
    }

    Result<::blockchain_ui::Pow_start_mining_response> pow_start_mining(
        Invocation&, const ::blockchain_ui::Pow_start_mining_request&) override {
        return engine_.pow_start_mining();
    }

    Result<::blockchain_ui::Pow_stop_mining_response> pow_stop_mining(
        Invocation&, const ::blockchain_ui::Pow_stop_mining_request&) override {
        return engine_.pow_stop_mining();
    }

    Result<::blockchain_ui::Refresh_blend_response> refresh_blend(
        Invocation&, const ::blockchain_ui::Refresh_blend_request&) override {
        return engine_.refresh_blend();
    }

    Result<::blockchain_ui::Blend_join_as_core_node_response> blend_join_as_core_node(
        Invocation&, const ::blockchain_ui::Blend_join_as_core_node_request& req) override {
        return engine_.blend_join_as_core_node(req);
    }

    Result<::blockchain_ui::Request_restart_blockchain_response> request_restart_blockchain(
        Invocation&, const ::blockchain_ui::Request_restart_blockchain_request&) override {
        return engine_.request_restart_blockchain();
    }

private:
    static EngineCallbacks make_callbacks(const Services& svc) {
        EngineCallbacks cb;
        cb.on_view_state_changed = [svc](const ::blockchain_ui::View_state_changed_event& ev) {
            (void)svc.publish("blockchain_ui.view_state_changed_event", ev);
        };
        cb.on_chain_event = [svc](const ::blockchain_ui::Chain_event& ev) {
            (void)svc.publish("blockchain_ui.chain_event", ev);
        };
        cb.on_error = [svc](const ::blockchain_ui::Error_event& ev) {
            (void)svc.publish("blockchain_ui.error_event", ev);
        };
        cb.on_accounts_delta = [svc](std::string_view event_id, std::span<const std::uint8_t> bytes) {
            return svc.publish_encoded(event_id, bytes);
        };
        cb.on_blocks_delta = [svc](std::string_view event_id, std::span<const std::uint8_t> bytes) {
            return svc.publish_encoded(event_id, bytes);
        };
        cb.on_claims_delta = [svc](std::string_view event_id, std::span<const std::uint8_t> bytes) {
            return svc.publish_encoded(event_id, bytes);
        };
        cb.on_pending_spends_delta = [svc](std::string_view event_id, std::span<const std::uint8_t> bytes) {
            return svc.publish_encoded(event_id, bytes);
        };
        return cb;
    }

    std::shared_ptr<LogosBlockchainClient> client_;
    std::shared_ptr<LogosIntentsClient> intents_client_;
    BlockchainUiEngine engine_;
};

}  // namespace

namespace logos {
namespace module LOGOS_SDK_HIDDEN {

::logos::sdk::Result<std::unique_ptr<BlockchainUiBackendBase>> create_blockchain_ui_backend(
    const ::logos::sdk::ModuleInit& init) {
    return std::unique_ptr<BlockchainUiBackendBase>(std::make_unique<BlockchainUiBackendModule>(init));
}

}  // namespace module
}  // namespace logos
