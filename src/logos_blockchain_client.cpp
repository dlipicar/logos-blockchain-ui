#include "logos_blockchain_client.hpp"

#include "blockchain_module_client.hpp"

#include <logos/sdk/cbor.hpp>
#include <logos/sdk/codec.hpp>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <string_view>
#include <type_traits>
#include <utility>
#include <variant>

namespace blockchain_ui_backend {

namespace {

using namespace ::logos::sdk;
using ::logos::client::BlockchainModuleClient;

template <class T>
concept HasUnavailableArm = requires(T t) {
    t.code;
    t.reason;
};

template <class T>
concept HasOnlyCodeField = requires(T t) { t.code; } && !requires(T t) { t.reason; };

template <class Enum>
std::string enum_to_wire_string(Enum value, std::string_view fallback) {
    auto enc = ::logos::sdk::encode(value);
    if (!enc) return std::string(fallback);
    auto dec = ::logos::sdk::cbor::decode(*enc);
    if (!dec || dec->kind() != ::logos::sdk::cbor::Kind::Text) return std::string(fallback);
    return std::string(dec->text_view());
}

std::string sdk_error_code_to_str(ErrorCode code) {
    switch (code) {
        case ErrorCode::Ok:
            return "ok";
        case ErrorCode::MethodNotFound:
            return "method-not-found";
        case ErrorCode::InvalidParams:
            return "invalid-argument";
        case ErrorCode::NotAuthorised:
            return "not-authorised";
        case ErrorCode::Transport:
            return "transport";
        case ErrorCode::Timeout:
            return "timed-out";
        case ErrorCode::VersionMismatch:
            return "version-mismatch";
        case ErrorCode::Module:
            return "module-error";
        case ErrorCode::NotReady:
            return "not-ready";
        case ErrorCode::Cancelled:
            return "cancelled";
    }
    return "unavailable";
}

template <class T>
ClientResult<T> from_sdk_failure(const Failure& f) {
    const bool unauth = (f.code == ErrorCode::NotAuthorised);
    return ClientResult<T>::failure(sdk_error_code_to_str(f.code), f.message.value_or(""), unauth,
                                    sdk_failure_outcome_unknown(f.code));
}

template <class Out, class CoreResp, class ExtractOk>
ClientResult<Out> unwrap_std_result(Result<CoreResp>&& r, ExtractOk&& extract) {
    if (!r) return from_sdk_failure<Out>(r.error());
    return std::visit(
        [&](const auto& arm) -> ClientResult<Out> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<Out>::failure(arm.code, arm.reason);
            } else {
                return ClientResult<Out>::success(extract(arm));
            }
        },
        r->arm);
}

std::string op_kind_string(const ::blockchain::Op& op) {
    return std::visit(
        [](const auto& arm) -> std::string {
            using A = std::decay_t<decltype(arm)>;
            if constexpr (std::is_same_v<A, ::blockchain::Transfer_op>) return "transfer";
            if constexpr (std::is_same_v<A, ::blockchain::Channel_config_op>) return "channel-config";
            if constexpr (std::is_same_v<A, ::blockchain::Channel_inscribe_op>) return "channel-inscribe";
            if constexpr (std::is_same_v<A, ::blockchain::Channel_deposit_op>) return "channel-deposit";
            if constexpr (std::is_same_v<A, ::blockchain::Channel_withdraw_op>) return "channel-withdraw";
            if constexpr (std::is_same_v<A, ::blockchain::Channel_transfer_op>) return "channel-transfer";
            if constexpr (std::is_same_v<A, ::blockchain::Sdp_declare_op>) return "sdp-declare";
            if constexpr (std::is_same_v<A, ::blockchain::Sdp_withdraw_op>) return "sdp-withdraw";
            if constexpr (std::is_same_v<A, ::blockchain::Sdp_active_op>) return "sdp-active";
            if constexpr (std::is_same_v<A, ::blockchain::Leader_claim_op>) return "leader-claim";
            if constexpr (std::is_same_v<A, ::blockchain::Pow_claim_op>) return "pow-claim";
            return "unknown";
        },
        op.arm);
}

BlockEventSummaryDto summarize_block_event(const ::blockchain::Block_event_item& item) {
    return std::visit(
        [](const auto& arm) -> BlockEventSummaryDto {
            using A = std::decay_t<decltype(arm)>;
            if constexpr (std::is_same_v<A, ::blockchain::Sdp_note_unlocked>) {
                return {"sdp-note-unlocked", "Blend stake note unlocked"};
            } else if constexpr (std::is_same_v<A, ::blockchain::Sdp_reward_distributed>) {
                return {"sdp-reward-distributed", "amount=" + std::to_string(arm.utxo.note.value)};
            } else if constexpr (std::is_same_v<A, ::blockchain::Deposit>) {
                return {"deposit", "amount=" + std::to_string(arm.amount)};
            } else if constexpr (std::is_same_v<A, ::blockchain::Leader_reward_claimed>) {
                return {"leader-reward-claimed", "amount=" + std::to_string(arm.utxo.note.value)};
            } else if constexpr (std::is_same_v<A, ::blockchain::Pow_reward_claimed>) {
                return {"pow-reward-claimed", "amount=" + std::to_string(arm.utxo.note.value)};
            } else {
                return {"event", ""};
            }
        },
        item.arm);
}

}  // namespace

LogosBlockchainClient::LogosBlockchainClient(const Services& services, std::uint64_t call_timeout_ms,
                                             LeaseSetup setup)
    : route_set_(setup.route_set ? setup.route_set() : RouteSet::create(services)),
      timeout_ms_(call_timeout_ms),
      tick_ms_(setup.tick_ms > 0 ? setup.tick_ms : 1u) {
    // [SPEC INTERFACE §5.1] The generated client's root and schema response; the lease makes each request key
    // (G339) and keeps the route [ROUTE-LEASE R1-R7].
    LeaseOptions options;
    options.clock = std::move(setup.clock);
    if (auto l = route_set_.lease(BlockchainModuleClient::route_request(), std::move(options))) lease_ = std::move(*l);
}

LogosBlockchainClient::~LogosBlockchainClient() { close(); }

void LogosBlockchainClient::close() noexcept {
    closed_.store(true, std::memory_order_release);
    {
        std::lock_guard<std::mutex> lock(tick_mu_);
        tick_stop_ = true;
    }
    tick_cv_.notify_all();
    if (ticker_.joinable() && ticker_.get_id() != std::this_thread::get_id()) ticker_.join();
    std::array<Listening, 3> subs;
    {
        std::lock_guard<std::mutex> lock(subs_mu_);
        subs.swap(listening_);
    }
    for (auto& l : subs) {
        if (l.sub) (void)l.sub->unsubscribe();
    }
    lease_.close();
    route_set_.close();
}

void LogosBlockchainClient::set_event_sink(BlockchainEventSink sink) {
    {
        std::lock_guard<std::mutex> lock(sink_mu_);
        sink_ = std::move(sink);
        has_sink_ = true;
    }
    maybe_listen();
}

// The events are subscribed once a call has opened the route, as before the lease, so `init` makes no Runtime Control
// call for them alone. From then on the tick keeps the lease and makes again a subscription that ended.
void LogosBlockchainClient::maybe_listen() {
    if (closed_.load(std::memory_order_acquire)) return;
    {
        std::lock_guard<std::mutex> lock(sink_mu_);
        if (!has_sink_) return;
    }
    if (lease_.runtime_route_id().empty()) return;  // no route opened yet
    if (listening_started_.exchange(true, std::memory_order_acq_rel)) return;
    arm_subscriptions();
    std::lock_guard<std::mutex> lock(tick_mu_);
    if (!ticker_.joinable() && !tick_stop_) ticker_ = std::thread([this] { tick_loop(); });
}

// [ROUTE-LEASE R6] Nothing but the events may use the route for a long time, so a renewal is asked for here, at
// least once per max(validity / 10, 5 s); the lease carries the subscriptions to the new handle. A subscription
// that was refused, or that ended on its own, is made again.
void LogosBlockchainClient::tick_loop() {
    std::unique_lock<std::mutex> lock(tick_mu_);
    while (!tick_stop_) {
        if (tick_cv_.wait_for(lock, std::chrono::milliseconds(tick_ms_), [this] { return tick_stop_; })) break;
        lock.unlock();
        (void)lease_.renew_if_due();
        arm_subscriptions();
        lock.lock();
    }
}

void LogosBlockchainClient::arm_subscriptions() {
    std::lock_guard<std::mutex> lock(subs_mu_);
    if (closed_.load(std::memory_order_acquire)) return;
    BlockchainModuleClient client(lease_);
    auto sink_copy = [this] {
        std::lock_guard<std::mutex> l(sink_mu_);
        return sink_;
    };
    auto arm = [&](Listening& slot, auto&& subscribe) {
        if (slot.sub && !(slot.ended && slot.ended->load(std::memory_order_acquire))) return;
        if (slot.sub) (void)slot.sub->unsubscribe();
        slot.sub.reset();
        auto ended = std::make_shared<std::atomic<bool>>(false);
        auto s = subscribe([ended](ErrorCode) { ended->store(true, std::memory_order_release); });
        if (!s) return;
        slot.sub = std::move(*s);
        slot.ended = std::move(ended);
    };

    arm(listening_[0], [&](EndCallback on_end) {
        return client.subscribe_chain_progress_event(
            [sink_copy](const ::blockchain::Chain_progress_event& ev) {
                const BlockchainEventSink copy = sink_copy();
                if (copy.on_chain_progress) {
                    copy.on_chain_progress({ev.header_id, ev.parent_id, ev.slot, ev.transactions,
                                            ev.tip, ev.tip_slot, ev.lib, ev.lib_slot});
                }
            },
            std::move(on_end));
    });
    arm(listening_[1], [&](EndCallback on_end) {
        return client.subscribe_new_block_event(
            [sink_copy](const ::blockchain::New_block_event& ev) {
                const BlockchainEventSink copy = sink_copy();
                if (copy.on_new_block) copy.on_new_block({ev.header_id, ev.parent_id, ev.slot, ev.transactions});
            },
            std::move(on_end));
    });
    arm(listening_[2], [&](EndCallback on_end) {
        return client.subscribe_lib_event(
            [sink_copy](const ::blockchain::Lib_event& ev) {
                const BlockchainEventSink copy = sink_copy();
                if (copy.on_lib) copy.on_lib({ev.header_id, ev.height});
            },
            std::move(on_end));
    });
}

template <class CoreResp, class PrepareFn>
Result<CoreResp> LogosBlockchainClient::invoke_route(PrepareFn&& prepare_fn, std::uint64_t timeout_ms) {
    if (closed_.load(std::memory_order_acquire)) {
        return unexpected(Failure(ErrorCode::NotReady, "blockchain_ui_backend is stopping"));
    }
    // [ROUTE-LEASE R7] Once more, on another handle, only when the first try never reached the provider
    // (`retry_is_safe`: NOT_AUTHORISED, NOT_READY). A spend answered TRANSPORT_ERROR is never sent again. The
    // wait is the deadline: no handle with less left (R8).
    auto out = lease_.call(
        [&](const Route& route) -> Result<CoreResp> {
            struct WaitState {
                std::mutex mu;
                std::condition_variable cv;
                bool done = false;
                Result<CoreResp> result = unexpected(Failure(ErrorCode::Timeout, "blockchain_module call timed out"));
            };
            auto wait = std::make_shared<WaitState>();

            BlockchainModuleClient client(route);
            auto prepared = prepare_fn(client, [wait](Result<CoreResp> r) {
                {
                    std::lock_guard<std::mutex> lock(wait->mu);
                    wait->result = std::move(r);
                    wait->done = true;
                }
                wait->cv.notify_one();
            });
            if (!prepared) return unexpected(std::move(prepared).error());
            if (auto sub = prepared->submit(); !sub) {
                prepared->release();
                return unexpected(std::move(sub).error());
            }

            const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms + 2000u);
            std::unique_lock<std::mutex> lock(wait->mu);
            while (!wait->done) {
                const auto now = std::chrono::steady_clock::now();
                if (closed_.load(std::memory_order_acquire) || now >= deadline) {
                    lock.unlock();
                    prepared->cancel();
                    prepared->release();
                    return closed_.load(std::memory_order_acquire)
                               ? unexpected(Failure(ErrorCode::Cancelled, "module shutting down"))
                               : unexpected(Failure(ErrorCode::Timeout, "blockchain_module call timed out"));
                }
                wait->cv.wait_until(lock, std::min(deadline, now + std::chrono::milliseconds(50)));
            }
            Result<CoreResp> out = std::move(wait->result);
            lock.unlock();
            prepared->release();
            return out;
        },
        timeout_ms + 2000u);
    maybe_listen();
    return out;
}

// --- Read & Explorer ---

ClientResult<NodeInfoDto> LogosBlockchainClient::node_info() {
    ::blockchain::Node_info_request req;
    auto r = invoke_route<::blockchain::Node_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_node_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<NodeInfoDto>(std::move(r), [](const auto& ok) {
        return NodeInfoDto{ok.version, ok.commit, ok.chain_id, ok.peer_id};
    });
}

ClientResult<CryptarchiaInfoDto> LogosBlockchainClient::cryptarchia_info() {
    ::blockchain::Cryptarchia_info_request req;
    auto r = invoke_route<::blockchain::Cryptarchia_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_cryptarchia_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<CryptarchiaInfoDto>(std::move(r), [](const auto& ok) {
        return CryptarchiaInfoDto{enum_to_wire_string(ok.mode, "other"), ok.tip, ok.lib, ok.slot, ok.height};
    });
}

ClientResult<NetworkInfoDto> LogosBlockchainClient::network_info() {
    ::blockchain::Network_info_request req;
    auto r = invoke_route<::blockchain::Network_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_network_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<NetworkInfoDto>(std::move(r), [](const auto& ok) {
        return NetworkInfoDto{ok.peers, ok.connections, ok.pending_connections, ok.discovered_peers};
    });
}

ClientResult<Bytes32> LogosBlockchainClient::fork_digest() {
    ::blockchain::Fork_digest_request req;
    auto r = invoke_route<::blockchain::Fork_digest_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_fork_digest(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<Bytes32>(std::move(r), [](const auto& ok) { return ok.fork_digest; });
}

ClientResult<TimeInfoDto> LogosBlockchainClient::time_info() {
    ::blockchain::Time_info_request req;
    auto r = invoke_route<::blockchain::Time_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_time_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<TimeInfoDto>(std::move(r), [](const auto& ok) {
        return TimeInfoDto{ok.genesis_time, ok.current_slot, ok.current_epoch};
    });
}

ClientResult<DeploymentInfoDto> LogosBlockchainClient::deployment_info() {
    ::blockchain::Deployment_info_request req;
    auto r = invoke_route<::blockchain::Deployment_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_deployment_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<DeploymentInfoDto>(std::move(r), [](const auto& ok) {
        return DeploymentInfoDto{ok.chain_id, ok.genesis_time, ok.node_version};
    });
}

ClientResult<BlocksPageDto> LogosBlockchainClient::blocks(std::uint64_t from_slot, std::uint64_t to_slot) {
    ::blockchain::Blocks_request req{from_slot, to_slot};
    auto r = invoke_route<::blockchain::Blocks_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blocks(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<BlocksPageDto>(std::move(r), [](const auto& ok) {
        BlocksPageDto page;
        page.lib_slot = ok.lib_slot;
        page.next_slot = ok.next_slot;
        page.blocks.reserve(ok.blocks.size());
        for (const auto& entry : ok.blocks) {
            BlockSummaryDto b = std::visit(
                [](const auto& arm) -> BlockSummaryDto {
                    BlockSummaryDto d;
                    if constexpr (requires { arm.block; }) {
                        d.found = true;
                        d.unmapped = false;
                        d.parent_id = arm.block.header.parent;
                        d.slot = arm.block.header.slot;
                        d.body_root = arm.block.header.body_root;
                        d.leader_key = arm.block.header.leader_proof.leader_key;
                        d.tx_total = static_cast<std::uint32_t>(arm.block.transactions.size());
                        d.uncles_total = static_cast<std::uint32_t>(arm.block.uncles.size());
                    } else {
                        d.found = true;
                        d.unmapped = true;
                        d.slot = arm.slot;
                    }
                    return d;
                },
                entry.arm);
            page.blocks.push_back(std::move(b));
        }
        return page;
    });
}

ClientResult<BlockSummaryDto> LogosBlockchainClient::block(const Bytes32& header_id) {
    ::blockchain::Block_request req{header_id};
    auto r = invoke_route<::blockchain::Block_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_block(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<BlockSummaryDto>(r.error());
    return std::visit(
        [&](const auto& arm) -> ClientResult<BlockSummaryDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<BlockSummaryDto>::failure(arm.code, arm.reason);
            } else if constexpr (requires { arm.block; }) {
                BlockSummaryDto d;
                d.found = true;
                d.header_id = header_id;
                d.parent_id = arm.block.header.parent;
                d.slot = arm.block.header.slot;
                d.body_root = arm.block.header.body_root;
                d.leader_key = arm.block.header.leader_proof.leader_key;
                d.tx_total = static_cast<std::uint32_t>(arm.block.transactions.size());
                d.uncles_total = static_cast<std::uint32_t>(arm.block.uncles.size());
                return ClientResult<BlockSummaryDto>::success(std::move(d));
            } else {
                BlockSummaryDto d;
                d.found = false;
                return ClientResult<BlockSummaryDto>::success(std::move(d));
            }
        },
        r->arm);
}

ClientResult<TransactionSummaryDto> LogosBlockchainClient::transaction(const Bytes32& tx_hash) {
    ::blockchain::Transaction_request req{tx_hash};
    auto r = invoke_route<::blockchain::Transaction_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_transaction(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<TransactionSummaryDto>(r.error());
    return std::visit(
        [](const auto& arm) -> ClientResult<TransactionSummaryDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<TransactionSummaryDto>::failure(arm.code, arm.reason);
            } else if constexpr (requires { arm.transaction; }) {
                TransactionSummaryDto d;
                d.found = true;
                d.fork_digest = arm.transaction.fork_digest;
                d.ops_total = static_cast<std::uint32_t>(arm.transaction.ops.size());
                d.op_kinds.reserve(arm.transaction.ops.size());
                for (const auto& sop : arm.transaction.ops) {
                    d.op_kinds.push_back(op_kind_string(sop.op));
                }
                return ClientResult<TransactionSummaryDto>::success(std::move(d));
            } else {
                return ClientResult<TransactionSummaryDto>::success(TransactionSummaryDto{});
            }
        },
        r->arm);
}

ClientResult<BlockEventsDto> LogosBlockchainClient::block_events(const Bytes32& header_id) {
    ::blockchain::Block_events_request req{header_id};
    auto r = invoke_route<::blockchain::Block_events_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_block_events(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<BlockEventsDto>(r.error());
    return std::visit(
        [](const auto& arm) -> ClientResult<BlockEventsDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<BlockEventsDto>::failure(arm.code, arm.reason);
            } else if constexpr (requires { arm.events; }) {
                BlockEventsDto d;
                d.found = true;
                d.events.reserve(arm.events.size());
                for (const auto& ev : arm.events) d.events.push_back(summarize_block_event(ev));
                return ClientResult<BlockEventsDto>::success(std::move(d));
            } else {
                return ClientResult<BlockEventsDto>::success(BlockEventsDto{});
            }
        },
        r->arm);
}

// --- Wallet & Spends ---

ClientResult<std::vector<Bytes32>> LogosBlockchainClient::known_addresses() {
    ::blockchain::Known_addresses_request req;
    auto r = invoke_route<::blockchain::Known_addresses_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_known_addresses(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<std::vector<Bytes32>>(std::move(r), [](const auto& ok) { return ok.addresses; });
}

ClientResult<BalanceDto> LogosBlockchainClient::balance(const Bytes32& address,
                                                        const std::optional<Bytes32>& tip) {
    ::blockchain::Balance_request req{address, tip};
    auto r = invoke_route<::blockchain::Balance_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_balance(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<BalanceDto>(r.error());
    return std::visit(
        [](const auto& arm) -> ClientResult<BalanceDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<BalanceDto>::failure(arm.code, arm.reason);
            } else if constexpr (requires { arm.balance; }) {
                return ClientResult<BalanceDto>::success({true, arm.tip, arm.balance});
            } else {
                return ClientResult<BalanceDto>::success(BalanceDto{});
            }
        },
        r->arm);
}

ClientResult<WalletNotesDto> LogosBlockchainClient::wallet_notes(const Bytes32& address,
                                                                 const std::optional<Bytes32>& tip) {
    ::blockchain::Wallet_notes_request req{address, tip};
    auto r = invoke_route<::blockchain::Wallet_notes_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_wallet_notes(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<WalletNotesDto>(r.error());
    return std::visit(
        [](const auto& arm) -> ClientResult<WalletNotesDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<WalletNotesDto>::failure(arm.code, arm.reason);
            } else if constexpr (requires { arm.notes; }) {
                WalletNotesDto d;
                d.found = true;
                d.tip = arm.tip;
                d.notes.reserve(arm.notes.size());
                for (const auto& n : arm.notes) d.notes.push_back({n.id, n.value});
                return ClientResult<WalletNotesDto>::success(std::move(d));
            } else {
                return ClientResult<WalletNotesDto>::success(WalletNotesDto{});
            }
        },
        r->arm);
}

ClientResult<Bytes32> LogosBlockchainClient::transfer_funds(const RequestId16& request_id,
                                                            const std::optional<Bytes32>& tip,
                                                            const Bytes32& change_public_key,
                                                            const std::vector<Bytes32>& funding_public_keys,
                                                            const Bytes32& recipient_public_key,
                                                            std::uint64_t amount) {
    ::blockchain::Transfer_funds_request req;
    req.request_id = request_id;
    req.tip = tip;
    req.change_public_key = change_public_key;
    req.funding_public_keys = funding_public_keys;
    req.recipient_public_key = recipient_public_key;
    req.amount = amount;

    const std::uint64_t spend_timeout_ms = 180000u;
    auto r = invoke_route<::blockchain::Transfer_funds_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_transfer_funds(req, spend_timeout_ms, std::forward<decltype(cb)>(cb));
        },
        spend_timeout_ms);
    return unwrap_std_result<Bytes32>(std::move(r), [](const auto& ok) { return ok.tx_hash; });
}

ClientResult<SpendStatusDto> LogosBlockchainClient::spend_status(const RequestId16& request_id) {
    ::blockchain::Spend_status_request req{request_id};
    auto r = invoke_route<::blockchain::Spend_status_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_spend_status(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    if (!r) return from_sdk_failure<SpendStatusDto>(r.error());
    return std::visit(
        [](const auto& arm) -> ClientResult<SpendStatusDto> {
            using Arm = std::decay_t<decltype(arm)>;
            if constexpr (HasUnavailableArm<Arm>) {
                return ClientResult<SpendStatusDto>::failure(arm.code, arm.reason);
            } else if constexpr (HasOnlyCodeField<Arm>) {
                SpendStatusDto d;
                d.status = "failed";
                d.fail_code = arm.code;
                return ClientResult<SpendStatusDto>::success(std::move(d));
            } else if constexpr (requires { arm.header_id; arm.slot; arm.tx_hash; }) {
                SpendStatusDto d;
                d.status = "included";
                d.tx_hash = arm.tx_hash;
                d.header_id = arm.header_id;
                d.slot = arm.slot;
                return ClientResult<SpendStatusDto>::success(std::move(d));
            } else if constexpr (requires { arm.unlocks_at_epoch; arm.tx_hash; }) {
                SpendStatusDto d;
                d.status = "withdrawn";
                d.tx_hash = arm.tx_hash;
                d.unlocks_at_epoch = arm.unlocks_at_epoch;
                return ClientResult<SpendStatusDto>::success(std::move(d));
            } else if constexpr (requires { arm.tx_hash; }) {
                SpendStatusDto d;
                d.status = "submitted";
                d.tx_hash = arm.tx_hash;
                return ClientResult<SpendStatusDto>::success(std::move(d));
            } else if constexpr (requires { arm.declaration_id; }) {
                SpendStatusDto d;
                d.status = "declared";
                d.declaration_id = arm.declaration_id;
                return ClientResult<SpendStatusDto>::success(std::move(d));
            } else {
                // Distinguish "unknown" / "running" / "interrupted" via CBOR encoding of the arm's status field.
                SpendStatusDto d;
                d.status = "unknown";
                if (auto enc = ::logos::sdk::encode(arm); enc) {
                    if (auto dec = ::logos::sdk::cbor::decode(*enc); dec && dec->kind() == ::logos::sdk::cbor::Kind::Map) {
                        if (const auto* st = dec->find("status"); st && st->kind() == ::logos::sdk::cbor::Kind::Text) {
                            d.status = std::string(st->text_view());
                        }
                    }
                }
                return ClientResult<SpendStatusDto>::success(std::move(d));
            }
        },
        r->arm);
}

// --- Keys ---

ClientResult<KeyResultDto> LogosBlockchainClient::generate_key(const std::string& title,
                                                               const std::string& key_type) {
    ::blockchain::Generate_key_request req;
    req.title = title;
    req.key_type = (key_type == "ed25519") ? ::blockchain::Key_type::Ed25519 : ::blockchain::Key_type::Zk;
    auto r = invoke_route<::blockchain::Generate_key_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_generate_key(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<KeyResultDto>(std::move(r), [](const auto& ok) {
        return KeyResultDto{ok.title, ok.public_key, "next-start"};
    });
}

ClientResult<KeyResultDto> LogosBlockchainClient::add_placed_key(const std::string& title,
                                                                 const std::string& key_type) {
    ::blockchain::Add_placed_key_request req;
    req.title = title;
    req.key_type = (key_type == "ed25519") ? ::blockchain::Key_type::Ed25519 : ::blockchain::Key_type::Zk;
    auto r = invoke_route<::blockchain::Add_placed_key_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_add_placed_key(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<KeyResultDto>(std::move(r), [](const auto& ok) {
        return KeyResultDto{ok.title, ok.public_key, "next-start"};
    });
}

// --- Leader & PoW v3 ---

ClientResult<LeaderAgedNotesDto> LogosBlockchainClient::leader_aged_notes(const std::optional<Bytes32>& tip) {
    ::blockchain::Leader_aged_notes_request req{tip};
    auto r = invoke_route<::blockchain::Leader_aged_notes_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_leader_aged_notes(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<LeaderAgedNotesDto>(std::move(r), [](const auto& ok) {
        LeaderAgedNotesDto d;
        d.tip = ok.tip;
        d.total_value = ok.total_value;
        d.notes.reserve(ok.notes.size());
        for (const auto& n : ok.notes) d.notes.push_back({n.id, n.value, n.public_key});
        return d;
    });
}

ClientResult<ClaimableVouchersDto> LogosBlockchainClient::claimable_vouchers(const std::optional<Bytes32>& tip) {
    ::blockchain::Claimable_vouchers_request req{tip};
    auto r = invoke_route<::blockchain::Claimable_vouchers_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_claimable_vouchers(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<ClaimableVouchersDto>(std::move(r), [](const auto& ok) {
        ClaimableVouchersDto d;
        d.tip = ok.tip;
        d.reward_amount = ok.reward_amount;
        d.total_claimable = ok.total_claimable;
        d.vouchers.reserve(ok.vouchers.size());
        for (const auto& v : ok.vouchers) d.vouchers.push_back({v.commitment, v.nullifier});
        return d;
    });
}

ClientResult<PowStatusDto> LogosBlockchainClient::pow_status() {
    ::blockchain::Pow_status_request req;
    auto r = invoke_route<::blockchain::Pow_status_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_pow_status(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<PowStatusDto>(std::move(r), [](const auto& ok) {
        return PowStatusDto{ok.mining, ok.rewards_enabled, ok.auto_claim.armed};
    });
}

ClientResult<PowClaimableRewardsDto> LogosBlockchainClient::pow_claimable_rewards() {
    ::blockchain::Pow_claimable_rewards_request req;
    auto r = invoke_route<::blockchain::Pow_claimable_rewards_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_pow_claimable_rewards(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<PowClaimableRewardsDto>(std::move(r), [](const auto& ok) {
        return PowClaimableRewardsDto{ok.claimable_tickets, ok.slots_until_expiry};
    });
}

ClientResult<Bytes32> LogosBlockchainClient::leader_claim(const RequestId16& request_id) {
    ::blockchain::Leader_claim_request req{request_id};
    const std::uint64_t spend_timeout_ms = 180000u;
    auto r = invoke_route<::blockchain::Leader_claim_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_leader_claim(req, spend_timeout_ms, std::forward<decltype(cb)>(cb));
        },
        spend_timeout_ms);
    return unwrap_std_result<Bytes32>(std::move(r), [](const auto& ok) { return ok.tx_hash; });
}

ClientResult<Bytes32> LogosBlockchainClient::pow_claim(const RequestId16& request_id,
                                                       const std::optional<Bytes32>& claim_address) {
    ::blockchain::Pow_claim_request req;
    req.request_id = request_id;
    req.claim_address = claim_address;
    const std::uint64_t spend_timeout_ms = 180000u;
    auto r = invoke_route<::blockchain::Pow_claim_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_pow_claim(req, spend_timeout_ms, std::forward<decltype(cb)>(cb));
        },
        spend_timeout_ms);
    return unwrap_std_result<Bytes32>(std::move(r), [](const auto& ok) { return ok.tx_hash; });
}

ClientResult<Unit> LogosBlockchainClient::pow_start_mining() {
    ::blockchain::Pow_start_mining_request req;
    auto r = invoke_route<::blockchain::Pow_start_mining_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_pow_start_mining(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<Unit>(std::move(r), [](const auto&) { return Unit{}; });
}

ClientResult<Unit> LogosBlockchainClient::pow_stop_mining() {
    ::blockchain::Pow_stop_mining_request req;
    auto r = invoke_route<::blockchain::Pow_stop_mining_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_pow_stop_mining(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<Unit>(std::move(r), [](const auto&) { return Unit{}; });
}

// --- Blend Network ---

ClientResult<BlendRequirementsDto> LogosBlockchainClient::blend_requirements() {
    ::blockchain::Blend_requirements_request req;
    auto r = invoke_route<::blockchain::Blend_requirements_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blend_requirements(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<BlendRequirementsDto>(std::move(r), [](const auto& ok) {
        return BlendRequirementsDto{ok.minimum_stake,
                                    ok.declaration_activation_delay_epochs,
                                    ok.withdrawal_unlock_delay_epochs,
                                    ok.inactivity_timeout_epochs,
                                    ok.minimum_network_size_for_rewards};
    });
}

ClientResult<BlendRewardsDto> LogosBlockchainClient::blend_rewards() {
    ::blockchain::Blend_rewards_request req;
    auto r = invoke_route<::blockchain::Blend_rewards_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blend_rewards(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<BlendRewardsDto>(std::move(r), [](const auto& ok) {
        BlendRewardsDto d;
        d.zk_id = ok.zk_id;
        if (ok.estimate) d.estimated_reward = ok.estimate->estimated_reward;
        return d;
    });
}

ClientResult<BlendStatusDto> LogosBlockchainClient::blend_status() {
    ::blockchain::Blend_status_request req;
    auto r = invoke_route<::blockchain::Blend_status_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blend_status(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<BlendStatusDto>(std::move(r), [](const auto& ok) {
        BlendStatusDto d;
        d.declaration_state = enum_to_wire_string(ok.declaration_state, "not-declared");
        d.current_epoch = ok.current_epoch;
        d.is_core = ok.core.has_value();
        d.epoch_peers_healthy = ok.core ? ok.core->epoch_peers_healthy : 0u;
        return d;
    });
}

ClientResult<BlendInfoDto> LogosBlockchainClient::blend_info() {
    ::blockchain::Blend_info_request req;
    auto r = invoke_route<::blockchain::Blend_info_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blend_info(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<BlendInfoDto>(std::move(r), [](const auto& ok) {
        return BlendInfoDto{ok.node_id, ok.core.has_value()};
    });
}

ClientResult<ParticipationDataDto> LogosBlockchainClient::participation_data() {
    ::blockchain::Participation_data_request req;
    auto r = invoke_route<::blockchain::Participation_data_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_participation_data(req, timeout_ms_, std::forward<decltype(cb)>(cb));
        },
        timeout_ms_);
    return unwrap_std_result<ParticipationDataDto>(std::move(r), [](const auto& ok) {
        return ParticipationDataDto{ok.stake_key, ok.leader_funding_key, ok.sdp_funding_key};
    });
}

ClientResult<Bytes32> LogosBlockchainClient::blend_join_as_core_node(
    const RequestId16& request_id, const std::string& locator, const std::optional<Bytes32>& service_note_id) {
    ::blockchain::Blend_join_as_core_node_request req;
    req.request_id = request_id;
    req.locator = locator;
    req.service_note_id = service_note_id;
    const std::uint64_t spend_timeout_ms = 180000u;
    auto r = invoke_route<::blockchain::Blend_join_as_core_node_response>(
        [&](BlockchainModuleClient& c, auto&& cb) {
            return c.prepare_blend_join_as_core_node(req, spend_timeout_ms, std::forward<decltype(cb)>(cb));
        },
        spend_timeout_ms);
    return unwrap_std_result<Bytes32>(std::move(r), [](const auto& ok) { return ok.declaration_id; });
}

}  // namespace blockchain_ui_backend
