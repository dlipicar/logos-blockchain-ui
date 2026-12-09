#ifndef LOGOS_BLOCKCHAIN_UI_CLIENT_IFACE_HPP
#define LOGOS_BLOCKCHAIN_UI_CLIENT_IFACE_HPP

#include <array>
#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace blockchain_ui_backend {

using Bytes32 = std::array<std::uint8_t, 32>;
using RequestId16 = std::array<std::uint8_t, 16>;

struct ClientError {
    std::string code;
    std::string detail;
    bool unauthorized = false;
    // The answer does not prove that the call did not run: TIMEOUT, CANCELLED and TRANSPORT_ERROR
    // (INTERFACE l.2024-2026), and MODULE_ERROR, which the provider gave after it started. A spend
    // answered this way may have happened (G472, G763).
    bool outcome_unknown = false;
};

template <class T>
struct ClientResult {
    std::optional<T> value;
    std::optional<ClientError> error;

    bool ok() const noexcept { return value.has_value(); }
    explicit operator bool() const noexcept { return ok(); }

    static ClientResult success(T v) {
        ClientResult r;
        r.value = std::move(v);
        return r;
    }

    static ClientResult failure(std::string code,
                                std::string detail = {},
                                bool unauthorized = false,
                                bool outcome_unknown = false) {
        ClientResult r;
        r.error = ClientError{std::move(code), std::move(detail), unauthorized, outcome_unknown};
        return r;
    }
};

struct Unit {};

// -- Read / Overview DTOs --

struct NodeInfoDto {
    std::string version;
    std::string commit;
    std::string chain_id;
    std::string peer_id;
};

struct CryptarchiaInfoDto {
    std::string mode;  // "bootstrapping" | "online" | "other"
    Bytes32 tip{};
    Bytes32 lib{};
    std::uint64_t slot = 0;
    std::uint64_t height = 0;
};

struct NetworkInfoDto {
    std::uint32_t peers = 0;
    std::uint32_t connections = 0;
    std::uint32_t pending_connections = 0;
    std::uint32_t discovered_peers = 0;
};

struct TimeInfoDto {
    std::int64_t genesis_time = 0;
    std::uint64_t current_slot = 0;
    std::uint32_t current_epoch = 0;
};

struct DeploymentInfoDto {
    std::string chain_id;
    std::uint32_t genesis_time = 0;
    std::string node_version;
};

// -- Explorer DTOs --

struct BlockSummaryDto {
    bool found = true;
    bool unmapped = false;
    Bytes32 header_id{};
    Bytes32 parent_id{};
    std::uint64_t slot = 0;
    Bytes32 body_root{};
    Bytes32 leader_key{};
    std::uint32_t tx_total = 0;
    std::uint32_t uncles_total = 0;
};

struct BlocksPageDto {
    std::vector<BlockSummaryDto> blocks;
    std::optional<std::uint64_t> next_slot;
    std::uint64_t lib_slot = 0;
};

struct TransactionSummaryDto {
    bool found = false;
    Bytes32 fork_digest{};
    std::uint32_t ops_total = 0;
    std::vector<std::string> op_kinds;
};

struct BlockEventSummaryDto {
    std::string kind;
    std::string summary;
};

struct BlockEventsDto {
    bool found = false;
    std::vector<BlockEventSummaryDto> events;
};

// -- Wallet & Spend DTOs --

struct BalanceDto {
    bool found = false;
    Bytes32 tip{};
    std::uint64_t balance = 0;
};

struct WalletNoteDto {
    Bytes32 id{};
    std::uint64_t value = 0;
};

struct WalletNotesDto {
    bool found = false;
    Bytes32 tip{};
    std::vector<WalletNoteDto> notes;
};

struct SpendStatusDto {
    std::string status;  // "unknown" | "running" | "interrupted" | "failed" | "submitted" | "withdrawn" | "declared" | "included"
    std::optional<std::string> fail_code;
    std::optional<Bytes32> tx_hash;
    std::optional<Bytes32> declaration_id;
    std::optional<Bytes32> header_id;
    std::optional<std::uint64_t> slot;
    std::optional<std::uint32_t> unlocks_at_epoch;
};

// -- Keys DTOs ([G473]) --

struct KeyResultDto {
    std::string title;
    Bytes32 public_key{};
    std::string applies;  // "next-start"
};

// -- Leader & PoW DTOs --

struct LeaderAgedNoteDto {
    Bytes32 id{};
    std::uint64_t value = 0;
    Bytes32 public_key{};
};

struct LeaderAgedNotesDto {
    Bytes32 tip{};
    std::vector<LeaderAgedNoteDto> notes;
    std::uint64_t total_value = 0;
};

struct ClaimableVoucherDto {
    Bytes32 commitment{};
    Bytes32 nullifier{};
};

struct ClaimableVouchersDto {
    Bytes32 tip{};
    std::vector<ClaimableVoucherDto> vouchers;
    std::uint64_t reward_amount = 0;
    std::uint64_t total_claimable = 0;
};

struct PowStatusDto {
    bool mining = false;
    bool rewards_enabled = false;
    bool auto_claim_armed = false;
};

struct PowClaimableRewardsDto {
    std::uint64_t claimable_tickets = 0;
    std::vector<std::uint64_t> slots_until_expiry;
};

// -- Blend DTOs --

struct BlendRequirementsDto {
    std::uint64_t minimum_stake = 0;
    std::uint32_t declaration_activation_delay_epochs = 0;
    std::uint32_t withdrawal_unlock_delay_epochs = 0;
    std::uint32_t inactivity_timeout_epochs = 0;
    std::uint64_t minimum_network_size_for_rewards = 0;
};

struct BlendRewardsDto {
    Bytes32 zk_id{};
    std::optional<std::uint64_t> estimated_reward;
};

struct BlendStatusDto {
    std::string declaration_state;
    std::uint32_t current_epoch = 0;
    bool is_core = false;
    std::uint64_t epoch_peers_healthy = 0;
};

struct BlendInfoDto {
    std::string node_id;
    bool is_core = false;
};

struct ParticipationDataDto {
    Bytes32 stake_key{};
    Bytes32 leader_funding_key{};
    Bytes32 sdp_funding_key{};
};

// -- Live Chain Events --

struct ChainProgressEventDto {
    Bytes32 header_id{};
    Bytes32 parent_id{};
    std::uint64_t slot = 0;
    std::uint32_t transactions = 0;
    Bytes32 tip{};
    std::uint64_t tip_slot = 0;
    Bytes32 lib{};
    std::uint64_t lib_slot = 0;
};

struct NewBlockEventDto {
    Bytes32 header_id{};
    Bytes32 parent_id{};
    std::uint64_t slot = 0;
    std::vector<Bytes32> transactions;
};

struct LibEventDto {
    Bytes32 header_id{};
    std::uint64_t height = 0;
};

struct BlockchainEventSink {
    std::function<void(const ChainProgressEventDto&)> on_chain_progress;
    std::function<void(const NewBlockEventDto&)> on_new_block;
    std::function<void(const LibEventDto&)> on_lib;
};

class IBlockchainClient {
public:
    virtual ~IBlockchainClient() = default;

    virtual void set_event_sink(BlockchainEventSink sink) = 0;

    // Read & Explorer
    virtual ClientResult<NodeInfoDto> node_info() = 0;
    virtual ClientResult<CryptarchiaInfoDto> cryptarchia_info() = 0;
    virtual ClientResult<NetworkInfoDto> network_info() = 0;
    virtual ClientResult<Bytes32> fork_digest() = 0;
    virtual ClientResult<TimeInfoDto> time_info() = 0;
    virtual ClientResult<DeploymentInfoDto> deployment_info() = 0;
    virtual ClientResult<BlocksPageDto> blocks(std::uint64_t from_slot, std::uint64_t to_slot) = 0;
    virtual ClientResult<BlockSummaryDto> block(const Bytes32& header_id) = 0;
    virtual ClientResult<TransactionSummaryDto> transaction(const Bytes32& tx_hash) = 0;
    virtual ClientResult<BlockEventsDto> block_events(const Bytes32& header_id) = 0;

    // Wallet & Spend Idempotency
    virtual ClientResult<std::vector<Bytes32>> known_addresses() = 0;
    virtual ClientResult<BalanceDto> balance(const Bytes32& address, const std::optional<Bytes32>& tip) = 0;
    virtual ClientResult<WalletNotesDto> wallet_notes(const Bytes32& address,
                                                      const std::optional<Bytes32>& tip) = 0;
    virtual ClientResult<Bytes32> transfer_funds(const RequestId16& request_id,
                                                 const std::optional<Bytes32>& tip,
                                                 const Bytes32& change_public_key,
                                                 const std::vector<Bytes32>& funding_public_keys,
                                                 const Bytes32& recipient_public_key,
                                                 std::uint64_t amount) = 0;
    virtual ClientResult<SpendStatusDto> spend_status(const RequestId16& request_id) = 0;

    // Keys
    virtual ClientResult<KeyResultDto> generate_key(const std::string& title, const std::string& key_type) = 0;
    virtual ClientResult<KeyResultDto> add_placed_key(const std::string& title, const std::string& key_type) = 0;

    // Leader & PoW v3
    virtual ClientResult<LeaderAgedNotesDto> leader_aged_notes(const std::optional<Bytes32>& tip) = 0;
    virtual ClientResult<ClaimableVouchersDto> claimable_vouchers(const std::optional<Bytes32>& tip) = 0;
    virtual ClientResult<PowStatusDto> pow_status() = 0;
    virtual ClientResult<PowClaimableRewardsDto> pow_claimable_rewards() = 0;
    virtual ClientResult<Bytes32> leader_claim(const RequestId16& request_id) = 0;
    virtual ClientResult<Bytes32> pow_claim(const RequestId16& request_id,
                                            const std::optional<Bytes32>& claim_address) = 0;
    virtual ClientResult<Unit> pow_start_mining() = 0;
    virtual ClientResult<Unit> pow_stop_mining() = 0;

    // Blend Network
    virtual ClientResult<BlendRequirementsDto> blend_requirements() = 0;
    virtual ClientResult<BlendRewardsDto> blend_rewards() = 0;
    virtual ClientResult<BlendStatusDto> blend_status() = 0;
    virtual ClientResult<BlendInfoDto> blend_info() = 0;
    virtual ClientResult<ParticipationDataDto> participation_data() = 0;
    virtual ClientResult<Bytes32> blend_join_as_core_node(const RequestId16& request_id,
                                                          const std::string& locator,
                                                          const std::optional<Bytes32>& service_note_id) = 0;
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_CLIENT_IFACE_HPP
