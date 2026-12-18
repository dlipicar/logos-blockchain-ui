#ifndef LOGOS_BLOCKCHAIN_UI_ENGINE_HPP
#define LOGOS_BLOCKCHAIN_UI_ENGINE_HPP

#include "blockchain_client_iface.hpp"
#include "blockchain_ui_backend.hpp"
#include "intents_client_iface.hpp"
#include "pending_spend_store.hpp"

#include <logos/view/cbor_list_source.hpp>

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace blockchain_ui_backend {

inline constexpr std::string_view kUncertainSpendWarning =
    "Spend outcome uncertain \xe2\x80\x94 never auto-retry with new ID";

inline constexpr std::string_view kNextStartKeyBannerMessage =
    "New key activates at next-start of blockchain_module";

inline constexpr std::string_view kBlendStakeLockWarningMessage =
    "Joining Blend locks your stake in 0.4.0 (blend_withdraw fails and HTTP /sdp/withdrawal is disabled; G761)";

inline constexpr std::string_view kRestartGuidanceMessage =
    "Open Logos Basecamp App Manager (or logosd) to restart blockchain_module.";

struct EngineCallbacks {
    std::function<void(const ::blockchain_ui::View_state_changed_event&)> on_view_state_changed;
    std::function<void(const ::blockchain_ui::Chain_event&)> on_chain_event;
    std::function<void(const ::blockchain_ui::Error_event&)> on_error;
    logos::view::CborListSource<::blockchain_ui::Account_row>::RawPublishFn on_accounts_delta;
    logos::view::CborListSource<::blockchain_ui::Block_row>::RawPublishFn on_blocks_delta;
    logos::view::CborListSource<::blockchain_ui::Claim_row>::RawPublishFn on_claims_delta;
    logos::view::CborListSource<::blockchain_ui::Pending_spend_row>::RawPublishFn on_pending_spends_delta;
};

class BlockchainUiEngine {
public:
    BlockchainUiEngine(std::shared_ptr<IBlockchainClient> client,
                       EngineCallbacks callbacks = {},
                       std::optional<std::string> state_dir = std::nullopt,
                       std::shared_ptr<IIntentsClient> intents_client = nullptr);

    // View state & CborListSource models
    ::blockchain_ui::Get_view_state_response get_view_state() const;
    ::blockchain_ui::Accounts_snapshot_response accounts_snapshot(
        const ::blockchain_ui::Accounts_snapshot_request& req) const;
    ::blockchain_ui::Blocks_snapshot_response blocks_snapshot(
        const ::blockchain_ui::Blocks_snapshot_request& req) const;
    ::blockchain_ui::Claims_snapshot_response claims_snapshot(
        const ::blockchain_ui::Claims_snapshot_request& req) const;
    ::blockchain_ui::Pending_spends_snapshot_response pending_spends_snapshot(
        const ::blockchain_ui::Pending_spends_snapshot_request& req) const;

    // Read & Explorer
    ::blockchain_ui::Refresh_overview_response refresh_overview();
    ::blockchain_ui::Load_blocks_response load_blocks(const ::blockchain_ui::Load_blocks_request& req);
    ::blockchain_ui::Clear_blocks_response clear_blocks();
    ::blockchain_ui::Get_block_response get_block(const ::blockchain_ui::Get_block_request& req);
    ::blockchain_ui::Get_transaction_response get_transaction(
        const ::blockchain_ui::Get_transaction_request& req);
    ::blockchain_ui::Get_block_events_response get_block_events(
        const ::blockchain_ui::Get_block_events_request& req);
    ::blockchain_ui::Set_remote_mode_response set_remote_mode(
        const ::blockchain_ui::Set_remote_mode_request& req);

    // Wallet & Spend Idempotency ([G472] / [G763])
    ::blockchain_ui::Refresh_accounts_response refresh_accounts();
    ::blockchain_ui::Get_wallet_notes_response get_wallet_notes(
        const ::blockchain_ui::Get_wallet_notes_request& req);
    ::blockchain_ui::Transfer_funds_response transfer_funds(
        const ::blockchain_ui::Transfer_funds_request& req);
    ::blockchain_ui::Poll_spend_status_response poll_spend_status(
        const ::blockchain_ui::Poll_spend_status_request& req);

    // Keys ([G473])
    ::blockchain_ui::Generate_key_response generate_key(const ::blockchain_ui::Generate_key_request& req);
    ::blockchain_ui::Add_placed_key_response add_placed_key(
        const ::blockchain_ui::Add_placed_key_request& req);
    ::blockchain_ui::Dismiss_next_start_key_banner_response dismiss_next_start_key_banner();

    // Leader & PoW v3 ([Owner Row 95 / O4])
    ::blockchain_ui::Refresh_claims_response refresh_claims();
    ::blockchain_ui::Leader_claim_response leader_claim();
    ::blockchain_ui::Pow_claim_response pow_claim(const ::blockchain_ui::Pow_claim_request& req);
    ::blockchain_ui::Pow_start_mining_response pow_start_mining();
    ::blockchain_ui::Pow_stop_mining_response pow_stop_mining();

    // Blend Network ([Owner Row 99 / G761])
    ::blockchain_ui::Refresh_blend_response refresh_blend();
    ::blockchain_ui::Blend_join_as_core_node_response blend_join_as_core_node(
        const ::blockchain_ui::Blend_join_as_core_node_request& req);

    // Module lifecycle intent ([Q-B2-3 / B2-C5])
    ::blockchain_ui::Request_restart_blockchain_response request_restart_blockchain();

    // Live blockchain_module v3 event handlers
    void handle_chain_progress(const ChainProgressEventDto& ev);
    void handle_new_block(const NewBlockEventDto& ev);
    void handle_lib(const LibEventDto& ev);

    // Utilities exposed for tests
    static std::string bytes_to_hex(const std::uint8_t* data, std::size_t len);
    static std::optional<Bytes32> parse_hex32(std::string_view hex);
    static std::optional<RequestId16> parse_hex16(std::string_view hex);
    static std::optional<std::uint64_t> parse_decimal_u64(std::string_view text);
    // [G472]/[G763] Whether a spend's failed answer leaves open that it spent: anything but the
    // module's own `failed { code }` and a refusal before the call ran.
    static bool spend_outcome_unknown(const ClientError& err);

private:
    static ::blockchain_ui::Sync_mode parse_sync_mode(const std::string& s) noexcept;
    static ::blockchain_ui::Failure make_failure(const ClientError& err);
    static std::uint64_t now_ms();
    static ::blockchain_ui::Pending_spend_row to_pending_row(const PendingSpendRecord& r);
    static PendingSpendRecord from_pending_row(const ::blockchain_ui::Pending_spend_row& r);

    void record_pending_spend_locked(const PendingSpendRecord& rec);
    void update_pending_spend_locked(const std::string& request_id_hex,
                                     const std::string& status,
                                     const std::string& tx_hash_hex,
                                     bool uncertain,
                                     const std::string& warning_message);
    void persist_pending_spends_locked() const;
    void recompute_uncertain_banner_locked(::blockchain_ui::View_state_changed_event& ev);
    // Records the spend as uncertain (never failed), raises the banner and tells the view.
    void mark_spend_uncertain(const std::string& request_id_hex);
    void emit_view_state(const ::blockchain_ui::View_state_changed_event& ev) const;
    void emit_error(const std::string& code, const std::string& message) const;

    std::shared_ptr<IBlockchainClient> client_;
    std::shared_ptr<IIntentsClient> intents_client_;
    EngineCallbacks callbacks_;
    PendingSpendStore spend_store_;

    mutable std::mutex mu_;
    ::blockchain_ui::Get_view_state_response state_;
    logos::view::CborListSource<::blockchain_ui::Account_row> accounts_;
    logos::view::CborListSource<::blockchain_ui::Block_row> blocks_;
    logos::view::CborListSource<::blockchain_ui::Claim_row> claims_;
    logos::view::CborListSource<::blockchain_ui::Pending_spend_row> pending_spends_;
    static constexpr std::size_t kMaxBlocks = 250u;
    static constexpr std::size_t kMaxPendingSpends = 200u;
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_ENGINE_HPP
