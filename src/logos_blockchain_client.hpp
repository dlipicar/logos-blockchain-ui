#ifndef LOGOS_BLOCKCHAIN_UI_LOGOS_CLIENT_HPP
#define LOGOS_BLOCKCHAIN_UI_LOGOS_CLIENT_HPP

#include "blockchain_client_iface.hpp"

#include <logos/sdk/consumer.hpp>
#include <logos/sdk/provider.hpp>

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

namespace blockchain_ui_backend {

// Whether an SDK-level failure leaves open that blockchain_module ran the call (INTERFACE
// l.2024-2026, G472). A cancel or timeout does not wait for the provider, a binding failure does
// not prove that it did not run, and a module error comes from the provider itself. The other codes
// are answered before dispatch: not ready, not authorised, invalid parameters, no such method,
// another version.
inline bool sdk_failure_outcome_unknown(::logos::sdk::ErrorCode code) noexcept {
    switch (code) {
        case ::logos::sdk::ErrorCode::Timeout:
        case ::logos::sdk::ErrorCode::Cancelled:
        case ::logos::sdk::ErrorCode::Transport:
        case ::logos::sdk::ErrorCode::Module:
            return true;
        default:
            return false;
    }
}

class LogosBlockchainClient final : public IBlockchainClient {
public:
    explicit LogosBlockchainClient(const ::logos::sdk::Services& services,
                                   std::uint64_t call_timeout_ms = 60000u);
    ~LogosBlockchainClient() override;

    void close() noexcept;

    void set_event_sink(BlockchainEventSink sink) override;

    ClientResult<NodeInfoDto> node_info() override;
    ClientResult<CryptarchiaInfoDto> cryptarchia_info() override;
    ClientResult<NetworkInfoDto> network_info() override;
    ClientResult<Bytes32> fork_digest() override;
    ClientResult<TimeInfoDto> time_info() override;
    ClientResult<DeploymentInfoDto> deployment_info() override;
    ClientResult<BlocksPageDto> blocks(std::uint64_t from_slot, std::uint64_t to_slot) override;
    ClientResult<BlockSummaryDto> block(const Bytes32& header_id) override;
    ClientResult<TransactionSummaryDto> transaction(const Bytes32& tx_hash) override;
    ClientResult<BlockEventsDto> block_events(const Bytes32& header_id) override;

    ClientResult<std::vector<Bytes32>> known_addresses() override;
    ClientResult<BalanceDto> balance(const Bytes32& address, const std::optional<Bytes32>& tip) override;
    ClientResult<WalletNotesDto> wallet_notes(const Bytes32& address,
                                              const std::optional<Bytes32>& tip) override;
    ClientResult<Bytes32> transfer_funds(const RequestId16& request_id,
                                         const std::optional<Bytes32>& tip,
                                         const Bytes32& change_public_key,
                                         const std::vector<Bytes32>& funding_public_keys,
                                         const Bytes32& recipient_public_key,
                                         std::uint64_t amount) override;
    ClientResult<SpendStatusDto> spend_status(const RequestId16& request_id) override;

    ClientResult<KeyResultDto> generate_key(const std::string& title, const std::string& key_type) override;
    ClientResult<KeyResultDto> add_placed_key(const std::string& title, const std::string& key_type) override;

    ClientResult<LeaderAgedNotesDto> leader_aged_notes(const std::optional<Bytes32>& tip) override;
    ClientResult<ClaimableVouchersDto> claimable_vouchers(const std::optional<Bytes32>& tip) override;
    ClientResult<PowStatusDto> pow_status() override;
    ClientResult<PowClaimableRewardsDto> pow_claimable_rewards() override;
    ClientResult<Bytes32> leader_claim(const RequestId16& request_id) override;
    ClientResult<Bytes32> pow_claim(const RequestId16& request_id,
                                    const std::optional<Bytes32>& claim_address) override;
    ClientResult<Unit> pow_start_mining() override;
    ClientResult<Unit> pow_stop_mining() override;

    ClientResult<BlendRequirementsDto> blend_requirements() override;
    ClientResult<BlendRewardsDto> blend_rewards() override;
    ClientResult<BlendStatusDto> blend_status() override;
    ClientResult<BlendInfoDto> blend_info() override;
    ClientResult<ParticipationDataDto> participation_data() override;
    ClientResult<Bytes32> blend_join_as_core_node(const RequestId16& request_id,
                                                  const std::string& locator,
                                                  const std::optional<Bytes32>& service_note_id) override;

private:
    ::logos::sdk::Result<::logos::sdk::Route> ensure_route();
    void invalidate_route(std::uint64_t route_id) noexcept;
    void arm_subscriptions_locked(const ::logos::sdk::Route& route);
    void clear_subscriptions_locked() noexcept;

    template <class CoreResp, class PrepareFn>
    ::logos::sdk::Result<CoreResp> invoke_route(PrepareFn&& prepare_fn, std::uint64_t timeout_ms);

    ::logos::sdk::RouteSet route_set_;
    std::uint64_t timeout_ms_;
    std::atomic<bool> closed_{false};

    std::mutex route_open_mu_;
    std::mutex route_mu_;
    std::optional<::logos::sdk::Route> route_;
    std::shared_ptr<std::atomic<bool>> route_alive_;
    std::vector<::logos::sdk::Subscription> subscriptions_;

    std::mutex sink_mu_;
    BlockchainEventSink sink_;
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_LOGOS_CLIENT_HPP
