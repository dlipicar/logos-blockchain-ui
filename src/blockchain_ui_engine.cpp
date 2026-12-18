#include "blockchain_ui_engine.hpp"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <limits>
#include <type_traits>
#include <utility>
#include <variant>

namespace blockchain_ui_backend {

namespace {

template <class T>
concept HasFailureField = requires(T t) { t.failure; };

template <class Variant>
struct FindOkArm;

template <class A, class B>
struct FindOkArm<std::variant<A, B>> {
    using type = std::conditional_t<!HasFailureField<A>, A, B>;
};

template <class Variant>
struct FindFailArm;

template <class A, class B>
struct FindFailArm<std::variant<A, B>> {
    using type = std::conditional_t<HasFailureField<A>, A, B>;
};

template <class Resp, class Fn>
Resp build_ok(Fn&& fill) {
    using OkArm = typename FindOkArm<decltype(Resp::arm)>::type;
    OkArm arm{};
    fill(arm);
    Resp r;
    r.arm = std::move(arm);
    return r;
}

template <class Resp>
Resp build_fail(const ::blockchain_ui::Failure& f) {
    using FailArm = typename FindFailArm<decltype(Resp::arm)>::type;
    FailArm arm{};
    arm.failure = f;
    Resp r;
    r.arm = std::move(arm);
    return r;
}

template <class Resp>
Resp build_fail(std::string code, std::string detail = {}) {
    ::blockchain_ui::Failure f;
    f.code = code.empty() ? "failed" : code.substr(0, 64u);
    if (!detail.empty()) f.detail = detail.substr(0, 512u);
    return build_fail<Resp>(f);
}

int hex_nibble(char c) noexcept {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

// Adds two unsigned decimal digit strings exactly (64-bit safe, arbitrary width).
std::string add_decimal_strings(std::string_view a, std::string_view b) {
    std::string out;
    int carry = 0;
    std::size_t i = a.size();
    std::size_t j = b.size();
    while (i > 0 || j > 0 || carry > 0) {
        int d = carry;
        if (i > 0) d += (a[--i] - '0');
        if (j > 0) d += (b[--j] - '0');
        out.push_back(static_cast<char>('0' + (d % 10)));
        carry = d / 10;
    }
    std::reverse(out.begin(), out.end());
    std::size_t nz = out.find_first_not_of('0');
    return (nz == std::string::npos) ? std::string("0") : out.substr(nz);
}

}  // namespace

BlockchainUiEngine::BlockchainUiEngine(std::shared_ptr<IBlockchainClient> client,
                                       EngineCallbacks callbacks,
                                       std::optional<std::string> state_dir,
                                       std::shared_ptr<IIntentsClient> intents_client)
    : client_(std::move(client)),
      intents_client_(std::move(intents_client)),
      callbacks_(std::move(callbacks)),
      spend_store_(std::move(state_dir)) {
    state_.sync_mode = ::blockchain_ui::Sync_mode::Offline;
    state_.tip_slot = "0";
    state_.tip_height = "0";
    state_.lib_slot = "0";
    state_.lib_height = "0";
    state_.peers_total = 0u;
    state_.connections_total = 0u;
    state_.discovered_peers = 0u;
    state_.genesis_time = "0";
    state_.current_slot = "0";
    state_.current_epoch = 0u;
    state_.pow_mining_active = false;
    state_.pow_rewards_enabled = false;
    state_.pow_auto_claim_armed = false;
    state_.pow_claimable_tickets = "0";
    state_.blend_declaration_state = "not-declared";
    state_.blend_is_core = false;
    state_.blend_epoch_peers_healthy = "0";
    state_.blend_minimum_stake = "0";
    state_.remote_mode = false;
    state_.can_spend = true;
    state_.can_manage_keys = true;
    state_.can_pow_mine = true;
    state_.pending_next_start_key_banner = false;
    state_.uncertain_spend_banner = false;

    if (callbacks_.on_accounts_delta) {
        accounts_.bind_raw_publisher(callbacks_.on_accounts_delta, "blockchain_ui.accounts_delta_event");
    }
    if (callbacks_.on_blocks_delta) {
        blocks_.bind_raw_publisher(callbacks_.on_blocks_delta, "blockchain_ui.blocks_delta_event");
    }
    if (callbacks_.on_claims_delta) {
        claims_.bind_raw_publisher(callbacks_.on_claims_delta, "blockchain_ui.claims_delta_event");
    }
    if (callbacks_.on_pending_spends_delta) {
        pending_spends_.bind_raw_publisher(callbacks_.on_pending_spends_delta,
                                           "blockchain_ui.pending_spends_delta_event");
    }

    // Reload persisted pending spends from `<state_dir>/pending_spends.cbor` ([G763]).
    auto loaded = spend_store_.load();
    if (!loaded.empty()) {
        std::vector<::blockchain_ui::Pending_spend_row> rows;
        rows.reserve(loaded.size());
        bool any_uncertain = false;
        for (const auto& rec : loaded) {
            if (rec.uncertain) any_uncertain = true;
            rows.push_back(to_pending_row(rec));
        }
        pending_spends_.reset(std::move(rows));
        state_.uncertain_spend_banner = any_uncertain;
    }

    if (client_) {
        BlockchainEventSink sink;
        sink.on_chain_progress = [this](const ChainProgressEventDto& ev) { handle_chain_progress(ev); };
        sink.on_new_block = [this](const NewBlockEventDto& ev) { handle_new_block(ev); };
        sink.on_lib = [this](const LibEventDto& ev) { handle_lib(ev); };
        client_->set_event_sink(std::move(sink));
    }
}

// --- Static utilities ---

std::string BlockchainUiEngine::bytes_to_hex(const std::uint8_t* data, std::size_t len) {
    static constexpr char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2u);
    for (std::size_t i = 0; i < len; ++i) {
        out.push_back(kHex[data[i] >> 4u]);
        out.push_back(kHex[data[i] & 0x0fu]);
    }
    return out;
}

std::optional<Bytes32> BlockchainUiEngine::parse_hex32(std::string_view hex) {
    if (hex.starts_with("0x") || hex.starts_with("0X")) hex.remove_prefix(2u);
    if (hex.size() != 64u) return std::nullopt;
    Bytes32 out{};
    for (std::size_t i = 0; i < 32u; ++i) {
        const int hi = hex_nibble(hex[i * 2u]);
        const int lo = hex_nibble(hex[i * 2u + 1u]);
        if (hi < 0 || lo < 0) return std::nullopt;
        out[i] = static_cast<std::uint8_t>((hi << 4) | lo);
    }
    return out;
}

std::optional<RequestId16> BlockchainUiEngine::parse_hex16(std::string_view hex) {
    if (hex.starts_with("0x") || hex.starts_with("0X")) hex.remove_prefix(2u);
    if (hex.size() != 32u) return std::nullopt;
    RequestId16 out{};
    for (std::size_t i = 0; i < 16u; ++i) {
        const int hi = hex_nibble(hex[i * 2u]);
        const int lo = hex_nibble(hex[i * 2u + 1u]);
        if (hi < 0 || lo < 0) return std::nullopt;
        out[i] = static_cast<std::uint8_t>((hi << 4) | lo);
    }
    return out;
}

std::optional<std::uint64_t> BlockchainUiEngine::parse_decimal_u64(std::string_view text) {
    if (text.empty()) return std::nullopt;
    std::uint64_t acc = 0;
    for (char c : text) {
        if (c < '0' || c > '9') return std::nullopt;
        const std::uint64_t digit = static_cast<std::uint64_t>(c - '0');
        if (acc > (std::numeric_limits<std::uint64_t>::max() - digit) / 10u) return std::nullopt;
        acc = acc * 10u + digit;
    }
    return acc;
}

::blockchain_ui::Sync_mode BlockchainUiEngine::parse_sync_mode(const std::string& s) noexcept {
    if (s == "online") return ::blockchain_ui::Sync_mode::Online;
    if (s == "bootstrapping") return ::blockchain_ui::Sync_mode::Bootstrapping;
    if (s == "other") return ::blockchain_ui::Sync_mode::Other;
    return ::blockchain_ui::Sync_mode::Offline;
}

::blockchain_ui::Failure BlockchainUiEngine::make_failure(const ClientError& err) {
    ::blockchain_ui::Failure f;
    f.code = err.code.empty() ? "unavailable" : err.code.substr(0, 64u);
    if (!err.detail.empty()) f.detail = err.detail.substr(0, 512u);
    return f;
}

std::uint64_t BlockchainUiEngine::now_ms() {
    return static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::system_clock::now().time_since_epoch())
            .count());
}

::blockchain_ui::Pending_spend_row BlockchainUiEngine::to_pending_row(const PendingSpendRecord& r) {
    ::blockchain_ui::Pending_spend_row row;
    row.request_id_hex = r.request_id_hex;
    row.kind = r.kind;
    row.recipient_hex = r.recipient_hex;
    row.amount_lepta = r.amount_lepta;
    row.status = r.status;
    row.tx_hash_hex = r.tx_hash_hex;
    row.uncertain = r.uncertain;
    row.warning_message = r.warning_message.substr(0, 256u);
    row.created_at_ms = r.created_at_ms;
    return row;
}

PendingSpendRecord BlockchainUiEngine::from_pending_row(const ::blockchain_ui::Pending_spend_row& r) {
    PendingSpendRecord rec;
    rec.request_id_hex = r.request_id_hex;
    rec.kind = r.kind;
    rec.recipient_hex = r.recipient_hex;
    rec.amount_lepta = r.amount_lepta;
    rec.status = r.status;
    rec.tx_hash_hex = r.tx_hash_hex;
    rec.uncertain = r.uncertain;
    rec.warning_message = r.warning_message;
    rec.created_at_ms = r.created_at_ms;
    return rec;
}

void BlockchainUiEngine::persist_pending_spends_locked() const {
    std::vector<PendingSpendRecord> recs;
    recs.reserve(pending_spends_.size());
    for (const auto& r : pending_spends_.rows()) recs.push_back(from_pending_row(r));
    (void)spend_store_.save(recs);
}

void BlockchainUiEngine::recompute_uncertain_banner_locked(::blockchain_ui::View_state_changed_event& ev) {
    bool any = false;
    for (const auto& r : pending_spends_.rows()) {
        if (r.uncertain) {
            any = true;
            break;
        }
    }
    if (state_.uncertain_spend_banner != any) {
        state_.uncertain_spend_banner = any;
        ev.uncertain_spend_banner = any;
    }
}

bool BlockchainUiEngine::spend_outcome_unknown(const ClientError& err) {
    // `request-interrupted`: the module cannot know the outcome (G763). `request-in-flight`: the
    // same id is still running, which the client's retry of a lost answer meets.
    return err.outcome_unknown || err.code == "request-interrupted" || err.code == "request-in-flight";
}

void BlockchainUiEngine::mark_spend_uncertain(const std::string& request_id_hex) {
    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(request_id_hex, "interrupted", "", true, std::string(kUncertainSpendWarning));
        recompute_uncertain_banner_locked(ev);
        state_.last_error = std::string(kUncertainSpendWarning);
        ev.last_error = state_.last_error;
    }
    emit_view_state(ev);
}

void BlockchainUiEngine::record_pending_spend_locked(const PendingSpendRecord& rec) {
    pending_spends_.push_front(to_pending_row(rec));
    if (pending_spends_.size() > kMaxPendingSpends) {
        pending_spends_.remove(kMaxPendingSpends, pending_spends_.size() - kMaxPendingSpends);
    }
    persist_pending_spends_locked();
}

void BlockchainUiEngine::update_pending_spend_locked(const std::string& request_id_hex,
                                                     const std::string& status,
                                                     const std::string& tx_hash_hex,
                                                     bool uncertain,
                                                     const std::string& warning_message) {
    for (std::size_t i = 0; i < pending_spends_.size(); ++i) {
        if (pending_spends_.at(i).request_id_hex == request_id_hex) {
            auto row = pending_spends_.at(i);
            row.status = status.substr(0, 32u);
            if (!tx_hash_hex.empty()) row.tx_hash_hex = tx_hash_hex.substr(0, 66u);
            row.uncertain = uncertain;
            row.warning_message = warning_message.substr(0, 256u);
            pending_spends_.update(i, std::move(row), {"status", "tx_hash_hex", "uncertain", "warning_message"});
            persist_pending_spends_locked();
            return;
        }
    }
}

void BlockchainUiEngine::emit_view_state(const ::blockchain_ui::View_state_changed_event& ev) const {
    if (callbacks_.on_view_state_changed) callbacks_.on_view_state_changed(ev);
}

void BlockchainUiEngine::emit_error(const std::string& code, const std::string& message) const {
    if (callbacks_.on_error && !message.empty()) {
        ::blockchain_ui::Error_event ev;
        ev.code = code.empty() ? "failed" : code.substr(0, 64u);
        ev.message = message.substr(0, 512u);
        callbacks_.on_error(ev);
    }
}

// --- View state & snapshots ---

::blockchain_ui::Get_view_state_response BlockchainUiEngine::get_view_state() const {
    std::lock_guard<std::mutex> lock(mu_);
    return state_;
}

::blockchain_ui::Accounts_snapshot_response BlockchainUiEngine::accounts_snapshot(
    const ::blockchain_ui::Accounts_snapshot_request& req) const {
    std::lock_guard<std::mutex> lock(mu_);
    const auto snap = accounts_.snapshot(req.offset.value_or(0u), req.limit.value_or(0u));
    ::blockchain_ui::Accounts_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

::blockchain_ui::Blocks_snapshot_response BlockchainUiEngine::blocks_snapshot(
    const ::blockchain_ui::Blocks_snapshot_request& req) const {
    std::lock_guard<std::mutex> lock(mu_);
    const auto snap = blocks_.snapshot(req.offset.value_or(0u), req.limit.value_or(0u));
    ::blockchain_ui::Blocks_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

::blockchain_ui::Claims_snapshot_response BlockchainUiEngine::claims_snapshot(
    const ::blockchain_ui::Claims_snapshot_request& req) const {
    std::lock_guard<std::mutex> lock(mu_);
    const auto snap = claims_.snapshot(req.offset.value_or(0u), req.limit.value_or(0u));
    ::blockchain_ui::Claims_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

::blockchain_ui::Pending_spends_snapshot_response BlockchainUiEngine::pending_spends_snapshot(
    const ::blockchain_ui::Pending_spends_snapshot_request& req) const {
    std::lock_guard<std::mutex> lock(mu_);
    const auto snap = pending_spends_.snapshot(req.offset.value_or(0u), req.limit.value_or(0u));
    ::blockchain_ui::Pending_spends_snapshot_response resp;
    resp.revision = snap.revision;
    resp.total = snap.total_count;
    resp.rows = snap.rows;
    return resp;
}

// --- Read & Explorer ---

::blockchain_ui::Refresh_overview_response BlockchainUiEngine::refresh_overview() {
    if (!client_) {
        return build_fail<::blockchain_ui::Refresh_overview_response>("unavailable", "blockchain client missing");
    }

    auto ni = client_->node_info();
    auto ci = client_->cryptarchia_info();
    auto net = client_->network_info();
    auto fd = client_->fork_digest();
    auto ti = client_->time_info();
    auto di = client_->deployment_info();

    if (!ni && !ci && !net && !fd && !ti && !di) {
        const auto f = make_failure(*ni.error);
        ::blockchain_ui::View_state_changed_event ev;
        {
            std::lock_guard<std::mutex> lock(mu_);
            state_.sync_mode = ::blockchain_ui::Sync_mode::Offline;
            state_.last_error = f.detail.value_or(f.code);
            ev.sync_mode = state_.sync_mode;
            ev.last_error = state_.last_error;
        }
        emit_view_state(ev);
        return build_fail<::blockchain_ui::Refresh_overview_response>(f);
    }

    ::blockchain_ui::View_state_changed_event ev;
    std::string chain_id, peer_id, tip_slot, tip_height, lib_slot, fork_hex;
    ::blockchain_ui::Sync_mode sync_mode = ::blockchain_ui::Sync_mode::Offline;
    std::uint32_t peers_total = 0u, current_epoch = 0u;
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (ni) {
            state_.node_version = ni.value->version.substr(0, 64u);
            state_.node_commit = ni.value->commit.substr(0, 64u);
            state_.chain_id = ni.value->chain_id.substr(0, 256u);
            state_.peer_id = ni.value->peer_id.substr(0, 128u);
            ev.node_version = state_.node_version;
            ev.node_commit = state_.node_commit;
            ev.chain_id = state_.chain_id;
            ev.peer_id = state_.peer_id;
        }
        if (ci) {
            state_.sync_mode = parse_sync_mode(ci.value->mode);
            state_.tip_hash = bytes_to_hex(ci.value->tip.data(), ci.value->tip.size());
            state_.lib_hash = bytes_to_hex(ci.value->lib.data(), ci.value->lib.size());
            state_.tip_slot = std::to_string(ci.value->slot);
            state_.tip_height = std::to_string(ci.value->height);
            ev.sync_mode = state_.sync_mode;
            ev.tip_hash = state_.tip_hash;
            ev.lib_hash = state_.lib_hash;
            ev.tip_slot = state_.tip_slot;
            ev.tip_height = state_.tip_height;
        }
        if (net) {
            state_.peers_total = net.value->peers;
            state_.connections_total = net.value->connections;
            state_.discovered_peers = net.value->discovered_peers;
            ev.peers_total = state_.peers_total;
            ev.connections_total = state_.connections_total;
            ev.discovered_peers = state_.discovered_peers;
        }
        if (fd) {
            state_.fork_digest_hex = bytes_to_hex(fd.value->data(), fd.value->size());
            ev.fork_digest_hex = state_.fork_digest_hex;
        }
        if (ti) {
            state_.genesis_time = std::to_string(ti.value->genesis_time);
            state_.current_slot = std::to_string(ti.value->current_slot);
            state_.current_epoch = ti.value->current_epoch;
            ev.genesis_time = state_.genesis_time;
            ev.current_slot = state_.current_slot;
            ev.current_epoch = state_.current_epoch;
        }
        if (di) {
            if (state_.chain_id.empty()) {
                state_.chain_id = di.value->chain_id.substr(0, 256u);
                ev.chain_id = state_.chain_id;
            }
            if (state_.node_version.empty()) {
                state_.node_version = di.value->node_version.substr(0, 64u);
                ev.node_version = state_.node_version;
            }
        }
        state_.last_error.clear();
        ev.last_error = std::string{};

        chain_id = state_.chain_id;
        peer_id = state_.peer_id;
        sync_mode = state_.sync_mode;
        tip_slot = state_.tip_slot;
        tip_height = state_.tip_height;
        lib_slot = state_.lib_slot;
        peers_total = state_.peers_total;
        fork_hex = state_.fork_digest_hex;
        current_epoch = state_.current_epoch;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Refresh_overview_response>([&](auto& ok) {
        ok.chain_id = std::move(chain_id);
        ok.peer_id = std::move(peer_id);
        ok.sync_mode = sync_mode;
        ok.tip_slot = std::move(tip_slot);
        ok.tip_height = std::move(tip_height);
        ok.lib_slot = std::move(lib_slot);
        ok.peers_total = peers_total;
        ok.fork_digest_hex = std::move(fork_hex);
        ok.current_epoch = current_epoch;
    });
}

::blockchain_ui::Load_blocks_response BlockchainUiEngine::load_blocks(
    const ::blockchain_ui::Load_blocks_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Load_blocks_response>("unavailable", "blockchain client missing");
    if (req.to_slot < req.from_slot) {
        return build_fail<::blockchain_ui::Load_blocks_response>("bad-request", "to_slot must be >= from_slot");
    }

    auto res = client_->blocks(req.from_slot, req.to_slot);
    if (!res) return build_fail<::blockchain_ui::Load_blocks_response>(make_failure(*res.error));

    const auto& page = *res.value;
    std::vector<::blockchain_ui::Block_row> rows;
    rows.reserve(page.blocks.size());
    for (auto it = page.blocks.rbegin(); it != page.blocks.rend(); ++it) {
        ::blockchain_ui::Block_row row;
        row.slot = std::to_string(it->slot);
        row.is_lib = (it->slot <= page.lib_slot);
        row.unmapped = it->unmapped;
        if (!it->unmapped) {
            row.parent_id_hex = bytes_to_hex(it->parent_id.data(), it->parent_id.size());
            row.leader_key_hex = bytes_to_hex(it->leader_key.data(), it->leader_key.size());
            row.tx_total = it->tx_total;
        }
        rows.push_back(std::move(row));
    }

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        blocks_.reset(std::move(rows));
        state_.lib_slot = std::to_string(page.lib_slot);
        ev.lib_slot = state_.lib_slot;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Load_blocks_response>([&](auto& ok) {
        ok.loaded_total = static_cast<std::uint32_t>(page.blocks.size());
        ok.lib_slot = std::to_string(page.lib_slot);
        if (page.next_slot) ok.next_slot = std::to_string(*page.next_slot);
    });
}

::blockchain_ui::Clear_blocks_response BlockchainUiEngine::clear_blocks() {
    std::lock_guard<std::mutex> lock(mu_);
    blocks_.reset({});
    return {};
}

::blockchain_ui::Get_block_response BlockchainUiEngine::get_block(
    const ::blockchain_ui::Get_block_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Get_block_response>("unavailable", "blockchain client missing");
    auto id = parse_hex32(req.header_id_hex);
    if (!id) return build_fail<::blockchain_ui::Get_block_response>("invalid-argument", "header_id_hex must be 32-byte hex");

    auto res = client_->block(*id);
    if (!res) return build_fail<::blockchain_ui::Get_block_response>(make_failure(*res.error));

    return build_ok<::blockchain_ui::Get_block_response>([&](auto& ok) {
        ok.found = res.value->found;
        if (res.value->found) {
            ok.header_id_hex = bytes_to_hex(id->data(), id->size());
            ok.parent_id_hex = bytes_to_hex(res.value->parent_id.data(), res.value->parent_id.size());
            ok.slot = std::to_string(res.value->slot);
            ok.body_root_hex = bytes_to_hex(res.value->body_root.data(), res.value->body_root.size());
            ok.leader_key_hex = bytes_to_hex(res.value->leader_key.data(), res.value->leader_key.size());
            ok.tx_total = res.value->tx_total;
            ok.uncles_total = res.value->uncles_total;
        }
    });
}

::blockchain_ui::Get_transaction_response BlockchainUiEngine::get_transaction(
    const ::blockchain_ui::Get_transaction_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Get_transaction_response>("unavailable", "blockchain client missing");
    auto hash = parse_hex32(req.tx_hash_hex);
    if (!hash) {
        return build_fail<::blockchain_ui::Get_transaction_response>("invalid-argument", "tx_hash_hex must be 32-byte hex");
    }

    auto res = client_->transaction(*hash);
    if (!res) return build_fail<::blockchain_ui::Get_transaction_response>(make_failure(*res.error));

    return build_ok<::blockchain_ui::Get_transaction_response>([&](auto& ok) {
        ok.found = res.value->found;
        if (res.value->found) {
            ok.tx_hash_hex = bytes_to_hex(hash->data(), hash->size());
            ok.fork_digest_hex = bytes_to_hex(res.value->fork_digest.data(), res.value->fork_digest.size());
            ok.ops_total = res.value->ops_total;
            ok.op_kinds = res.value->op_kinds;
        }
    });
}

::blockchain_ui::Get_block_events_response BlockchainUiEngine::get_block_events(
    const ::blockchain_ui::Get_block_events_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Get_block_events_response>("unavailable", "blockchain client missing");
    auto id = parse_hex32(req.header_id_hex);
    if (!id) {
        return build_fail<::blockchain_ui::Get_block_events_response>("invalid-argument", "header_id_hex must be 32-byte hex");
    }

    auto res = client_->block_events(*id);
    if (!res) return build_fail<::blockchain_ui::Get_block_events_response>(make_failure(*res.error));

    return build_ok<::blockchain_ui::Get_block_events_response>([&](auto& ok) {
        ok.found = res.value->found;
        for (const auto& e : res.value->events) {
            ::blockchain_ui::Block_event_summary s;
            s.kind = e.kind.substr(0, 32u);
            s.summary = e.summary.substr(0, 256u);
            ok.events.push_back(std::move(s));
        }
    });
}

::blockchain_ui::Set_remote_mode_response BlockchainUiEngine::set_remote_mode(
    const ::blockchain_ui::Set_remote_mode_request& req) {
    // [G758]: In Mode T2-Remote, spend/keys/pow-mining ("remote": "never") degrade to read-only explorer mode.
    ::blockchain_ui::View_state_changed_event ev;
    ::blockchain_ui::Set_remote_mode_response resp;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.remote_mode = req.remote_mode;
        state_.can_spend = !req.remote_mode;
        state_.can_manage_keys = !req.remote_mode;
        state_.can_pow_mine = !req.remote_mode;

        ev.remote_mode = state_.remote_mode;
        ev.can_spend = state_.can_spend;
        ev.can_manage_keys = state_.can_manage_keys;
        ev.can_pow_mine = state_.can_pow_mine;

        resp.remote_mode = state_.remote_mode;
        resp.can_spend = state_.can_spend;
        resp.can_manage_keys = state_.can_manage_keys;
        resp.can_pow_mine = state_.can_pow_mine;
    }
    emit_view_state(ev);
    return resp;
}

// --- Wallet & Spend Idempotency ([G472] / [G763]) ---

::blockchain_ui::Refresh_accounts_response BlockchainUiEngine::refresh_accounts() {
    if (!client_) return build_fail<::blockchain_ui::Refresh_accounts_response>("unavailable", "blockchain client missing");

    auto addrs = client_->known_addresses();
    if (!addrs) return build_fail<::blockchain_ui::Refresh_accounts_response>(make_failure(*addrs.error));

    std::vector<::blockchain_ui::Account_row> rows;
    rows.reserve(addrs.value->size());
    std::string total_lepta = "0";

    for (const auto& addr : *addrs.value) {
        ::blockchain_ui::Account_row row;
        row.address_hex = bytes_to_hex(addr.data(), addr.size());
        row.balance_lepta = "0";
        row.notes_total = 0u;
        row.loaded = false;

        if (auto bal = client_->balance(addr, std::nullopt); bal && bal.value->found) {
            row.balance_lepta = std::to_string(bal.value->balance);
            row.tip_hash = bytes_to_hex(bal.value->tip.data(), bal.value->tip.size());
            row.loaded = true;
            total_lepta = add_decimal_strings(total_lepta, row.balance_lepta);
        }
        if (auto notes = client_->wallet_notes(addr, std::nullopt); notes && notes.value->found) {
            row.notes_total = static_cast<std::uint32_t>(notes.value->notes.size());
        }
        rows.push_back(std::move(row));
    }

    const std::uint32_t total_accounts = static_cast<std::uint32_t>(rows.size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        accounts_.reset(std::move(rows));
    }

    return build_ok<::blockchain_ui::Refresh_accounts_response>([&](auto& ok) {
        ok.accounts_total = total_accounts;
        ok.total_balance_lepta = std::move(total_lepta);
    });
}

::blockchain_ui::Get_wallet_notes_response BlockchainUiEngine::get_wallet_notes(
    const ::blockchain_ui::Get_wallet_notes_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Get_wallet_notes_response>("unavailable", "blockchain client missing");
    auto addr = parse_hex32(req.address_hex);
    if (!addr) {
        return build_fail<::blockchain_ui::Get_wallet_notes_response>("invalid-argument", "address_hex must be 32-byte hex");
    }
    std::optional<Bytes32> tip;
    if (req.tip_hex) {
        tip = parse_hex32(*req.tip_hex);
        if (!tip) return build_fail<::blockchain_ui::Get_wallet_notes_response>("invalid-argument", "invalid tip_hex");
    }

    auto res = client_->wallet_notes(*addr, tip);
    if (!res) return build_fail<::blockchain_ui::Get_wallet_notes_response>(make_failure(*res.error));

    return build_ok<::blockchain_ui::Get_wallet_notes_response>([&](auto& ok) {
        ok.found = res.value->found;
        if (res.value->found) {
            ok.tip_hash = bytes_to_hex(res.value->tip.data(), res.value->tip.size());
            for (const auto& n : res.value->notes) {
                ::blockchain_ui::Wallet_note_summary s;
                s.note_id_hex = bytes_to_hex(n.id.data(), n.id.size());
                s.value_lepta = std::to_string(n.value);
                ok.notes.push_back(std::move(s));
            }
        }
    });
}

::blockchain_ui::Transfer_funds_response BlockchainUiEngine::transfer_funds(
    const ::blockchain_ui::Transfer_funds_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Transfer_funds_response>("unavailable", "blockchain client missing");

    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_spend) {
            return build_fail<::blockchain_ui::Transfer_funds_response>(
                "not-authorised", "Wallet spend disabled in remote/read-only mode (G758)");
        }
    }

    auto change_pk = parse_hex32(req.change_public_key_hex);
    auto recip_pk = parse_hex32(req.recipient_public_key_hex);
    auto amount = parse_decimal_u64(req.amount_lepta);
    if (!change_pk || !recip_pk || !amount || *amount == 0u || req.funding_public_keys_hex.empty()) {
        return build_fail<::blockchain_ui::Transfer_funds_response>(
            "invalid-argument", "invalid key hex or non-positive lepta amount");
    }

    std::vector<Bytes32> funding_pks;
    funding_pks.reserve(req.funding_public_keys_hex.size());
    for (const auto& h : req.funding_public_keys_hex) {
        auto pk = parse_hex32(h);
        if (!pk) {
            return build_fail<::blockchain_ui::Transfer_funds_response>("invalid-argument", "invalid funding key hex");
        }
        funding_pks.push_back(*pk);
    }

    std::optional<Bytes32> tip;
    if (req.tip_hex) {
        tip = parse_hex32(*req.tip_hex);
        if (!tip) return build_fail<::blockchain_ui::Transfer_funds_response>("invalid-argument", "invalid tip_hex");
    }

    // [G472] / [G763]: Generate CSPRNG 16-byte request_id and persist BEFORE invoking blockchain_module!
    const RequestId16 request_id = generate_csprng_request_id();
    const std::string req_id_hex = bytes_to_hex(request_id.data(), request_id.size());
    const std::string recip_hex = bytes_to_hex(recip_pk->data(), recip_pk->size());

    {
        std::lock_guard<std::mutex> lock(mu_);
        PendingSpendRecord rec;
        rec.request_id_hex = req_id_hex;
        rec.kind = "transfer";
        rec.recipient_hex = recip_hex;
        rec.amount_lepta = std::to_string(*amount);
        rec.status = "pending";
        rec.uncertain = false;
        rec.created_at_ms = now_ms();
        record_pending_spend_locked(rec);
    }

    auto res = client_->transfer_funds(request_id, tip, *change_pk, funding_pks, *recip_pk, *amount);
    if (!res) {
        // [G472]/[G763] A spend that may have happened is uncertain, never failed: the user checks
        // its status instead of paying again under a new id.
        if (spend_outcome_unknown(*res.error)) {
            mark_spend_uncertain(req_id_hex);
            return build_ok<::blockchain_ui::Transfer_funds_response>([&](auto& ok) {
                ok.status = ::blockchain_ui::Transfer_funds_response_AR_Map_request_id_hex_status_uncertain_Status::Interrupted;
                ok.request_id_hex = req_id_hex;
                ok.uncertain = true;
                ok.warning_message = std::string(kUncertainSpendWarning);
            });
        }

        // [G758] Graceful degradation on NotAuthorised
        if (res.error->unauthorized) {
            ::blockchain_ui::View_state_changed_event ev;
            {
                std::lock_guard<std::mutex> lock(mu_);
                state_.can_spend = false;
                ev.can_spend = false;
                update_pending_spend_locked(req_id_hex, "failed", "", false, "unauthorized");
            }
            emit_view_state(ev);
        } else {
            std::lock_guard<std::mutex> lock(mu_);
            update_pending_spend_locked(req_id_hex, "failed", "", false, res.error->code);
        }
        return build_fail<::blockchain_ui::Transfer_funds_response>(make_failure(*res.error));
    }

    const std::string tx_hex = bytes_to_hex(res.value->data(), res.value->size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "submitted", tx_hex, false, "");
    }

    return build_ok<::blockchain_ui::Transfer_funds_response>([&](auto& ok) {
        ok.status = ::blockchain_ui::Transfer_funds_response_AR_Map_request_id_hex_status_uncertain_Status::Submitted;
        ok.request_id_hex = req_id_hex;
        ok.tx_hash_hex = tx_hex;
        ok.uncertain = false;
    });
}

::blockchain_ui::Poll_spend_status_response BlockchainUiEngine::poll_spend_status(
    const ::blockchain_ui::Poll_spend_status_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Poll_spend_status_response>("unavailable", "blockchain client missing");
    auto rid = parse_hex16(req.request_id_hex);
    if (!rid) {
        return build_fail<::blockchain_ui::Poll_spend_status_response>("invalid-argument", "request_id_hex must be 16-byte hex");
    }

    auto res = client_->spend_status(*rid);
    if (!res) return build_fail<::blockchain_ui::Poll_spend_status_response>(make_failure(*res.error));

    const auto& st = *res.value;
    const std::string rid_hex = bytes_to_hex(rid->data(), rid->size());
    const std::string tx_hex = st.tx_hash ? bytes_to_hex(st.tx_hash->data(), st.tx_hash->size()) : std::string{};

    ::blockchain_ui::View_state_changed_event ev;
    bool state_changed = false;
    bool uncertain = (st.status == "interrupted");
    {
        std::lock_guard<std::mutex> lock(mu_);
        // [G472] `unknown` does not settle a spend already uncertain: the module forgets a finished
        // record after ten minutes, so only the chain can tell.
        if (st.status == "unknown") {
            for (const auto& r : pending_spends_.rows()) {
                if (r.request_id_hex == rid_hex) {
                    uncertain = uncertain || r.uncertain;
                    break;
                }
            }
        }
        const std::string warning = uncertain ? std::string(kUncertainSpendWarning) : std::string{};
        update_pending_spend_locked(rid_hex, st.status, tx_hex, uncertain, warning);
        const bool before = state_.uncertain_spend_banner;
        recompute_uncertain_banner_locked(ev);
        state_changed = (before != state_.uncertain_spend_banner);
    }
    if (state_changed) emit_view_state(ev);

    return build_ok<::blockchain_ui::Poll_spend_status_response>([&](auto& ok) {
        ok.request_id_hex = rid_hex;
        ok.status = st.status;
        if (!tx_hex.empty()) ok.tx_hash_hex = tx_hex;
        if (st.declaration_id) {
            ok.declaration_id_hex = bytes_to_hex(st.declaration_id->data(), st.declaration_id->size());
        }
        if (st.header_id) ok.header_id_hex = bytes_to_hex(st.header_id->data(), st.header_id->size());
        if (st.slot) ok.slot = std::to_string(*st.slot);
        ok.unlocks_at_epoch = st.unlocks_at_epoch;
        ok.uncertain = uncertain;
        if (uncertain) ok.warning_message = std::string(kUncertainSpendWarning);
    });
}

// --- Keys ([G473]) ---

::blockchain_ui::Generate_key_response BlockchainUiEngine::generate_key(
    const ::blockchain_ui::Generate_key_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Generate_key_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_manage_keys) {
            return build_fail<::blockchain_ui::Generate_key_response>(
                "not-authorised", "Key management disabled in remote/read-only mode (G758)");
        }
    }

    const std::string kt = (req.key_type == ::blockchain_ui::Key_type::Ed25519) ? "ed25519" : "zk";
    auto res = client_->generate_key(req.title, kt);
    if (!res) {
        if (res.error->unauthorized) {
            ::blockchain_ui::View_state_changed_event ev;
            {
                std::lock_guard<std::mutex> lock(mu_);
                state_.can_manage_keys = false;
                ev.can_manage_keys = false;
            }
            emit_view_state(ev);
        }
        return build_fail<::blockchain_ui::Generate_key_response>(make_failure(*res.error));
    }

    // [G473]: Latch next-start activation banner!
    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.pending_next_start_key_banner = true;
        ev.pending_next_start_key_banner = true;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Generate_key_response>([&](auto& ok) {
        ok.title = res.value->title;
        ok.public_key_hex = bytes_to_hex(res.value->public_key.data(), res.value->public_key.size());
        ok.applies = res.value->applies;
        ok.banner_message = std::string(kNextStartKeyBannerMessage);
    });
}

::blockchain_ui::Add_placed_key_response BlockchainUiEngine::add_placed_key(
    const ::blockchain_ui::Add_placed_key_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Add_placed_key_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_manage_keys) {
            return build_fail<::blockchain_ui::Add_placed_key_response>(
                "not-authorised", "Key management disabled in remote/read-only mode (G758)");
        }
    }

    const std::string kt = (req.key_type == ::blockchain_ui::Key_type::Ed25519) ? "ed25519" : "zk";
    auto res = client_->add_placed_key(req.title, kt);
    if (!res) {
        if (res.error->unauthorized) {
            ::blockchain_ui::View_state_changed_event ev;
            {
                std::lock_guard<std::mutex> lock(mu_);
                state_.can_manage_keys = false;
                ev.can_manage_keys = false;
            }
            emit_view_state(ev);
        }
        return build_fail<::blockchain_ui::Add_placed_key_response>(make_failure(*res.error));
    }

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.pending_next_start_key_banner = true;
        ev.pending_next_start_key_banner = true;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Add_placed_key_response>([&](auto& ok) {
        ok.title = res.value->title;
        ok.public_key_hex = bytes_to_hex(res.value->public_key.data(), res.value->public_key.size());
        ok.applies = res.value->applies;
        ok.banner_message = std::string(kNextStartKeyBannerMessage);
    });
}

::blockchain_ui::Dismiss_next_start_key_banner_response BlockchainUiEngine::dismiss_next_start_key_banner() {
    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.pending_next_start_key_banner = false;
        ev.pending_next_start_key_banner = false;
    }
    emit_view_state(ev);
    return {false};
}

// --- Leader & PoW v3 ([Owner Row 95 / O4]) ---

::blockchain_ui::Refresh_claims_response BlockchainUiEngine::refresh_claims() {
    if (!client_) return build_fail<::blockchain_ui::Refresh_claims_response>("unavailable", "blockchain client missing");

    auto aged = client_->leader_aged_notes(std::nullopt);
    auto vouchers = client_->claimable_vouchers(std::nullopt);
    auto pow_st = client_->pow_status();
    auto pow_rew = client_->pow_claimable_rewards();

    if (!aged && !vouchers && !pow_st && !pow_rew) {
        return build_fail<::blockchain_ui::Refresh_claims_response>(make_failure(*aged.error));
    }

    std::vector<::blockchain_ui::Claim_row> rows;
    std::string aged_total = "0";
    std::uint32_t vouchers_total = 0u;
    std::string vouchers_claimable = "0";
    bool mining_active = false;
    bool rewards_enabled = false;
    bool auto_claim_armed = false;
    std::string pow_tickets = "0";

    if (aged) {
        aged_total = std::to_string(aged.value->total_value);
        for (const auto& n : aged.value->notes) {
            ::blockchain_ui::Claim_row row;
            row.claim_id = "aged-" + bytes_to_hex(n.id.data(), n.id.size()).substr(0, 16u);
            row.kind = ::blockchain_ui::Claim_kind::Aged_note;
            row.amount_lepta = std::to_string(n.value);
            row.address_hex = bytes_to_hex(n.public_key.data(), n.public_key.size());
            row.status = "eligible";
            rows.push_back(std::move(row));
        }
    }
    if (vouchers) {
        vouchers_total = static_cast<std::uint32_t>(vouchers.value->vouchers.size());
        vouchers_claimable = std::to_string(vouchers.value->total_claimable);
        for (const auto& v : vouchers.value->vouchers) {
            ::blockchain_ui::Claim_row row;
            row.claim_id = "voucher-" + bytes_to_hex(v.nullifier.data(), v.nullifier.size()).substr(0, 16u);
            row.kind = ::blockchain_ui::Claim_kind::Leader;
            row.amount_lepta = std::to_string(vouchers.value->reward_amount);
            row.nullifier_hex = bytes_to_hex(v.nullifier.data(), v.nullifier.size());
            row.status = "claimable";
            rows.push_back(std::move(row));
        }
    }
    if (pow_st) {
        mining_active = pow_st.value->mining;
        rewards_enabled = pow_st.value->rewards_enabled;
        auto_claim_armed = pow_st.value->auto_claim_armed;
    }
    if (pow_rew) {
        pow_tickets = std::to_string(pow_rew.value->claimable_tickets);
        for (std::size_t i = 0; i < pow_rew.value->slots_until_expiry.size(); ++i) {
            ::blockchain_ui::Claim_row row;
            row.claim_id = "pow-" + std::to_string(i + 1u);
            row.kind = ::blockchain_ui::Claim_kind::Pow;
            row.slots_until_expiry = std::to_string(pow_rew.value->slots_until_expiry[i]);
            row.status = "claimable";
            rows.push_back(std::move(row));
        }
    }

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        claims_.reset(std::move(rows));
        state_.pow_mining_active = mining_active;
        state_.pow_rewards_enabled = rewards_enabled;
        state_.pow_auto_claim_armed = auto_claim_armed;
        state_.pow_claimable_tickets = pow_tickets;

        ev.pow_mining_active = mining_active;
        ev.pow_rewards_enabled = rewards_enabled;
        ev.pow_auto_claim_armed = auto_claim_armed;
        ev.pow_claimable_tickets = pow_tickets;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Refresh_claims_response>([&](auto& ok) {
        ok.aged_notes_total_lepta = std::move(aged_total);
        ok.vouchers_total = vouchers_total;
        ok.vouchers_claimable_lepta = std::move(vouchers_claimable);
        ok.pow_mining_active = mining_active;
        ok.pow_claimable_tickets = std::move(pow_tickets);
    });
}

::blockchain_ui::Leader_claim_response BlockchainUiEngine::leader_claim() {
    if (!client_) return build_fail<::blockchain_ui::Leader_claim_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_spend) {
            return build_fail<::blockchain_ui::Leader_claim_response>(
                "not-authorised", "Leader claim disabled in remote/read-only mode (G758)");
        }
    }

    const RequestId16 request_id = generate_csprng_request_id();
    const std::string req_id_hex = bytes_to_hex(request_id.data(), request_id.size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        record_pending_spend_locked({req_id_hex, "leader-claim", "", "0", "pending", "", false, "", now_ms()});
    }

    auto res = client_->leader_claim(request_id);
    if (!res) {
        if (spend_outcome_unknown(*res.error)) {  // [G472]/[G763]
            mark_spend_uncertain(req_id_hex);
            return build_ok<::blockchain_ui::Leader_claim_response>([&](auto& ok) {
                ok.status = decltype(ok.status)::Interrupted;
                ok.request_id_hex = req_id_hex;
                ok.uncertain = true;
                ok.warning_message = std::string(kUncertainSpendWarning);
            });
        }
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "failed", "", false, res.error->code);
        return build_fail<::blockchain_ui::Leader_claim_response>(make_failure(*res.error));
    }

    const std::string tx_hex = bytes_to_hex(res.value->data(), res.value->size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "submitted", tx_hex, false, "");
    }
    return build_ok<::blockchain_ui::Leader_claim_response>([&](auto& ok) {
        ok.status = decltype(ok.status)::Submitted;
        ok.request_id_hex = req_id_hex;
        ok.tx_hash_hex = tx_hex;
        ok.uncertain = false;
    });
}

::blockchain_ui::Pow_claim_response BlockchainUiEngine::pow_claim(
    const ::blockchain_ui::Pow_claim_request& req) {
    if (!client_) return build_fail<::blockchain_ui::Pow_claim_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_spend) {
            return build_fail<::blockchain_ui::Pow_claim_response>(
                "not-authorised", "PoW claim disabled in remote/read-only mode (G758)");
        }
    }

    std::optional<Bytes32> claim_addr;
    if (req.claim_address_hex) {
        claim_addr = parse_hex32(*req.claim_address_hex);
        if (!claim_addr) {
            return build_fail<::blockchain_ui::Pow_claim_response>("invalid-argument", "invalid claim_address_hex");
        }
    }

    const RequestId16 request_id = generate_csprng_request_id();
    const std::string req_id_hex = bytes_to_hex(request_id.data(), request_id.size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        record_pending_spend_locked({req_id_hex, "pow-claim", req.claim_address_hex.value_or(""), "0", "pending", "",
                                     false, "", now_ms()});
    }

    auto res = client_->pow_claim(request_id, claim_addr);
    if (!res) {
        if (spend_outcome_unknown(*res.error)) {  // [G472]/[G763]
            mark_spend_uncertain(req_id_hex);
            return build_ok<::blockchain_ui::Pow_claim_response>([&](auto& ok) {
                ok.status = decltype(ok.status)::Interrupted;
                ok.request_id_hex = req_id_hex;
                ok.uncertain = true;
                ok.warning_message = std::string(kUncertainSpendWarning);
            });
        }
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "failed", "", false, res.error->code);
        return build_fail<::blockchain_ui::Pow_claim_response>(make_failure(*res.error));
    }

    const std::string tx_hex = bytes_to_hex(res.value->data(), res.value->size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "submitted", tx_hex, false, "");
    }
    return build_ok<::blockchain_ui::Pow_claim_response>([&](auto& ok) {
        ok.status = decltype(ok.status)::Submitted;
        ok.request_id_hex = req_id_hex;
        ok.tx_hash_hex = tx_hex;
        ok.uncertain = false;
    });
}

::blockchain_ui::Pow_start_mining_response BlockchainUiEngine::pow_start_mining() {
    if (!client_) return build_fail<::blockchain_ui::Pow_start_mining_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_pow_mine) {
            return build_fail<::blockchain_ui::Pow_start_mining_response>(
                "not-authorised", "PoW mining disabled in remote/read-only mode (G758)");
        }
    }

    auto res = client_->pow_start_mining();
    if (!res) {
        if (res.error->unauthorized) {
            ::blockchain_ui::View_state_changed_event ev;
            {
                std::lock_guard<std::mutex> lock(mu_);
                state_.can_pow_mine = false;
                ev.can_pow_mine = false;
            }
            emit_view_state(ev);
        }
        return build_fail<::blockchain_ui::Pow_start_mining_response>(make_failure(*res.error));
    }

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.pow_mining_active = true;
        ev.pow_mining_active = true;
    }
    emit_view_state(ev);
    return build_ok<::blockchain_ui::Pow_start_mining_response>([](auto& ok) { ok.mining = true; });
}

::blockchain_ui::Pow_stop_mining_response BlockchainUiEngine::pow_stop_mining() {
    if (!client_) return build_fail<::blockchain_ui::Pow_stop_mining_response>("unavailable", "blockchain client missing");
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_pow_mine) {
            return build_fail<::blockchain_ui::Pow_stop_mining_response>(
                "not-authorised", "PoW mining disabled in remote/read-only mode (G758)");
        }
    }

    auto res = client_->pow_stop_mining();
    if (!res) {
        if (res.error->unauthorized) {
            ::blockchain_ui::View_state_changed_event ev;
            {
                std::lock_guard<std::mutex> lock(mu_);
                state_.can_pow_mine = false;
                ev.can_pow_mine = false;
            }
            emit_view_state(ev);
        }
        return build_fail<::blockchain_ui::Pow_stop_mining_response>(make_failure(*res.error));
    }

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.pow_mining_active = false;
        ev.pow_mining_active = false;
    }
    emit_view_state(ev);
    return build_ok<::blockchain_ui::Pow_stop_mining_response>([](auto& ok) { ok.mining = false; });
}

// --- Blend Network ([Owner Row 99 / G761]) ---

::blockchain_ui::Refresh_blend_response BlockchainUiEngine::refresh_blend() {
    if (!client_) return build_fail<::blockchain_ui::Refresh_blend_response>("unavailable", "blockchain client missing");

    auto reqs = client_->blend_requirements();
    auto st = client_->blend_status();
    auto info = client_->blend_info();
    auto rews = client_->blend_rewards();
    auto part = client_->participation_data();

    if (!reqs && !st && !info) {
        return build_fail<::blockchain_ui::Refresh_blend_response>(make_failure(*st.error));
    }

    std::string decl_state = st ? st.value->declaration_state : "not-declared";
    std::uint32_t cur_epoch = st ? st.value->current_epoch : 0u;
    std::string min_stake = reqs ? std::to_string(reqs.value->minimum_stake) : "0";
    std::uint32_t act_delay = reqs ? reqs.value->declaration_activation_delay_epochs : 0u;
    std::uint32_t wdraw_delay = reqs ? reqs.value->withdrawal_unlock_delay_epochs : 0u;
    std::string node_id = info ? info.value->node_id : "";
    bool is_core = (st && st.value->is_core) || (info && info.value->is_core);
    std::string healthy_peers = st ? std::to_string(st.value->epoch_peers_healthy) : "0";
    std::string est_reward =
        (rews && rews.value->estimated_reward) ? std::to_string(*rews.value->estimated_reward) : "0";
    std::string stake_key =
        part ? bytes_to_hex(part.value->stake_key.data(), part.value->stake_key.size()) : "";

    ::blockchain_ui::View_state_changed_event ev;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.blend_declaration_state = decl_state.substr(0, 32u);
        state_.blend_is_core = is_core;
        state_.blend_epoch_peers_healthy = healthy_peers;
        state_.blend_minimum_stake = min_stake;

        ev.blend_declaration_state = state_.blend_declaration_state;
        ev.blend_is_core = state_.blend_is_core;
        ev.blend_epoch_peers_healthy = state_.blend_epoch_peers_healthy;
        ev.blend_minimum_stake = state_.blend_minimum_stake;
    }
    emit_view_state(ev);

    return build_ok<::blockchain_ui::Refresh_blend_response>([&](auto& ok) {
        ok.declaration_state = std::move(decl_state);
        ok.current_epoch = cur_epoch;
        ok.minimum_stake_lepta = std::move(min_stake);
        ok.activation_delay_epochs = act_delay;
        ok.withdrawal_unlock_delay_epochs = wdraw_delay;
        ok.node_id = std::move(node_id);
        ok.is_core = is_core;
        ok.epoch_peers_healthy = std::move(healthy_peers);
        ok.estimated_reward_lepta = std::move(est_reward);
        ok.stake_key_hex = std::move(stake_key);
    });
}

::blockchain_ui::Blend_join_as_core_node_response BlockchainUiEngine::blend_join_as_core_node(
    const ::blockchain_ui::Blend_join_as_core_node_request& req) {
    // [Owner Row 99 / G761]: Mandatory stake-lock acknowledgement guard!
    if (!req.acknowledge_stake_lock_warning) {
        return build_fail<::blockchain_ui::Blend_join_as_core_node_response>(
            "stake-lock-not-acknowledged", std::string(kBlendStakeLockWarningMessage));
    }
    if (!client_) {
        return build_fail<::blockchain_ui::Blend_join_as_core_node_response>("unavailable", "blockchain client missing");
    }
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode || !state_.can_spend) {
            return build_fail<::blockchain_ui::Blend_join_as_core_node_response>(
                "not-authorised", "Blend join disabled in remote/read-only mode (G758)");
        }
    }

    std::optional<Bytes32> note_id;
    if (req.service_note_id_hex) {
        note_id = parse_hex32(*req.service_note_id_hex);
        if (!note_id) {
            return build_fail<::blockchain_ui::Blend_join_as_core_node_response>(
                "invalid-argument", "service_note_id_hex must be 32-byte hex");
        }
    }

    const RequestId16 request_id = generate_csprng_request_id();
    const std::string req_id_hex = bytes_to_hex(request_id.data(), request_id.size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        record_pending_spend_locked({req_id_hex, "blend-join", req.locator.substr(0, 66u), "0", "pending", "",
                                     false, "", now_ms()});
    }

    auto res = client_->blend_join_as_core_node(request_id, req.locator, note_id);
    if (!res) {
        if (spend_outcome_unknown(*res.error)) {  // [G472]/[G763]
            mark_spend_uncertain(req_id_hex);
            return build_ok<::blockchain_ui::Blend_join_as_core_node_response>([&](auto& ok) {
                ok.status = decltype(ok.status)::Interrupted;
                ok.request_id_hex = req_id_hex;
                ok.uncertain = true;
                ok.warning_message = std::string(kUncertainSpendWarning);
            });
        }
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "failed", "", false, res.error->code);
        return build_fail<::blockchain_ui::Blend_join_as_core_node_response>(make_failure(*res.error));
    }

    const std::string decl_hex = bytes_to_hex(res.value->data(), res.value->size());
    {
        std::lock_guard<std::mutex> lock(mu_);
        update_pending_spend_locked(req_id_hex, "declared", decl_hex, false, "");
    }
    return build_ok<::blockchain_ui::Blend_join_as_core_node_response>([&](auto& ok) {
        ok.status = decltype(ok.status)::Declared;
        ok.request_id_hex = req_id_hex;
        ok.declaration_id_hex = decl_hex;
        ok.uncertain = false;
    });
}

// --- Live blockchain_module v3 events ---

void BlockchainUiEngine::handle_chain_progress(const ChainProgressEventDto& ev) {
    const std::string hdr_hex = bytes_to_hex(ev.header_id.data(), ev.header_id.size());
    const std::string parent_hex = bytes_to_hex(ev.parent_id.data(), ev.parent_id.size());
    const std::string tip_hex = bytes_to_hex(ev.tip.data(), ev.tip.size());
    const std::string lib_hex = bytes_to_hex(ev.lib.data(), ev.lib.size());

    ::blockchain_ui::View_state_changed_event vs;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.tip_hash = tip_hex;
        state_.tip_slot = std::to_string(ev.tip_slot);
        state_.lib_hash = lib_hex;
        state_.lib_slot = std::to_string(ev.lib_slot);
        vs.tip_hash = state_.tip_hash;
        vs.tip_slot = state_.tip_slot;
        vs.lib_hash = state_.lib_hash;
        vs.lib_slot = state_.lib_slot;

        bool found = false;
        for (std::size_t i = 0; i < blocks_.size(); ++i) {
            if (blocks_.at(i).header_id_hex == hdr_hex) {
                auto row = blocks_.at(i);
                row.tx_total = ev.transactions;
                row.is_lib = (ev.slot <= ev.lib_slot);
                blocks_.update(i, std::move(row), {"tx_total", "is_lib"});
                found = true;
                break;
            }
        }
        if (!found) {
            ::blockchain_ui::Block_row row;
            row.header_id_hex = hdr_hex;
            row.parent_id_hex = parent_hex;
            row.slot = std::to_string(ev.slot);
            row.tx_total = ev.transactions;
            row.is_lib = (ev.slot <= ev.lib_slot);
            row.unmapped = false;
            blocks_.push_front(std::move(row));
            if (blocks_.size() > kMaxBlocks) blocks_.remove(kMaxBlocks, blocks_.size() - kMaxBlocks);
        }
    }
    emit_view_state(vs);

    if (callbacks_.on_chain_event) {
        ::blockchain_ui::Chain_event ce;
        ce.kind = ::blockchain_ui::Chain_event_Kind::Progress;
        ce.header_id_hex = hdr_hex;
        ce.slot = std::to_string(ev.slot);
        ce.height = state_.tip_height;
        ce.tx_total = ev.transactions;
        callbacks_.on_chain_event(ce);
    }
}

void BlockchainUiEngine::handle_new_block(const NewBlockEventDto& ev) {
    const std::string hdr_hex = bytes_to_hex(ev.header_id.data(), ev.header_id.size());
    const std::string parent_hex = bytes_to_hex(ev.parent_id.data(), ev.parent_id.size());
    const std::uint32_t txs = static_cast<std::uint32_t>(ev.transactions.size());

    {
        std::lock_guard<std::mutex> lock(mu_);
        bool found = false;
        for (std::size_t i = 0; i < blocks_.size(); ++i) {
            if (blocks_.at(i).header_id_hex == hdr_hex) {
                auto row = blocks_.at(i);
                row.tx_total = txs;
                blocks_.update(i, std::move(row), {"tx_total"});
                found = true;
                break;
            }
        }
        if (!found) {
            ::blockchain_ui::Block_row row;
            row.header_id_hex = hdr_hex;
            row.parent_id_hex = parent_hex;
            row.slot = std::to_string(ev.slot);
            row.tx_total = txs;
            row.is_lib = false;
            row.unmapped = false;
            blocks_.push_front(std::move(row));
            if (blocks_.size() > kMaxBlocks) blocks_.remove(kMaxBlocks, blocks_.size() - kMaxBlocks);
        }
    }

    if (callbacks_.on_chain_event) {
        ::blockchain_ui::Chain_event ce;
        ce.kind = ::blockchain_ui::Chain_event_Kind::New_block;
        ce.header_id_hex = hdr_hex;
        ce.slot = std::to_string(ev.slot);
        ce.tx_total = txs;
        callbacks_.on_chain_event(ce);
    }
}

void BlockchainUiEngine::handle_lib(const LibEventDto& ev) {
    const std::string hdr_hex = bytes_to_hex(ev.header_id.data(), ev.header_id.size());
    const std::string h_str = std::to_string(ev.height);

    ::blockchain_ui::View_state_changed_event vs;
    {
        std::lock_guard<std::mutex> lock(mu_);
        state_.lib_hash = hdr_hex;
        state_.lib_height = h_str;
        vs.lib_hash = state_.lib_hash;
        vs.lib_height = state_.lib_height;

        for (std::size_t i = 0; i < blocks_.size(); ++i) {
            if (blocks_.at(i).header_id_hex == hdr_hex && !blocks_.at(i).is_lib) {
                auto row = blocks_.at(i);
                row.is_lib = true;
                blocks_.update(i, std::move(row), {"is_lib"});
                break;
            }
        }
    }
    emit_view_state(vs);

    if (callbacks_.on_chain_event) {
        ::blockchain_ui::Chain_event ce;
        ce.kind = ::blockchain_ui::Chain_event_Kind::Lib;
        ce.header_id_hex = hdr_hex;
        ce.height = h_str;
        ce.tx_total = 0u;
        callbacks_.on_chain_event(ce);
    }
}

// --- Module lifecycle intent ([Q-B2-3 / B2-C5]) ---

::blockchain_ui::Request_restart_blockchain_response BlockchainUiEngine::request_restart_blockchain() {
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (state_.remote_mode) {
            return build_fail<::blockchain_ui::Request_restart_blockchain_response>(
                "remote-mode", "Restart is disabled in remote read-only mode (G758).");
        }
    }
    if (!intents_client_) {
        return build_fail<::blockchain_ui::Request_restart_blockchain_response>(
            "unavailable", std::string(kRestartGuidanceMessage));
    }

    auto res = intents_client_->invoke_restart_blockchain_intent();
    if (!res) {
        std::string detail = std::string(kRestartGuidanceMessage);
        if (!res.error->detail.empty()) {
            detail = res.error->detail + " — " + detail;
        }
        return build_fail<::blockchain_ui::Request_restart_blockchain_response>(
            res.error->code.empty() ? "unavailable" : res.error->code, std::move(detail));
    }

    return build_ok<::blockchain_ui::Request_restart_blockchain_response>([&](auto& ok) {
        ok.intent = res.value->intent.empty() ? "basecamp.apps.open" : res.value->intent.substr(0, 64u);
        ok.handle = res.value->handle.empty() ? "requested" : res.value->handle.substr(0, 64u);
        ok.message = "Opened App Manager to restart blockchain_module.";
    });
}

}  // namespace blockchain_ui_backend
