#ifndef LOGOS_BLOCKCHAIN_UI_PENDING_SPEND_STORE_HPP
#define LOGOS_BLOCKCHAIN_UI_PENDING_SPEND_STORE_HPP

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace blockchain_ui_backend {

struct PendingSpendRecord {
    std::string request_id_hex;  // 32 lowercase hex chars (16 CSPRNG bytes)
    std::string kind;            // "transfer", "leader-claim", "pow-claim", "blend-join"
    std::string recipient_hex;
    std::string amount_lepta;
    std::string status;          // "pending", "submitted", "declared", "interrupted", "failed", "included", "unknown", "running"
    std::string tx_hash_hex;
    bool uncertain = false;
    std::string warning_message;
    std::uint64_t created_at_ms = 0;

    friend bool operator==(const PendingSpendRecord&, const PendingSpendRecord&) = default;
};

// Generates 16 cryptographically random bytes for `blockchain.request_id` ([G472] / [G763]).
std::array<std::uint8_t, 16> generate_csprng_request_id();

// Persists pending spend `request_id`s in `<state_dir>/pending_spends.cbor` using deterministic CBOR
// with atomic write-and-rename so interrupted spends are never forgotten across restarts ([G763]).
class PendingSpendStore {
public:
    explicit PendingSpendStore(std::optional<std::string> state_dir = std::nullopt);

    const std::optional<std::string>& file_path() const noexcept { return file_path_; }

    std::vector<PendingSpendRecord> load() const;
    bool save(const std::vector<PendingSpendRecord>& records) const;

private:
    std::optional<std::string> file_path_;
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_PENDING_SPEND_STORE_HPP
