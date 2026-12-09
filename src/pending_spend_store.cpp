#include "pending_spend_store.hpp"

#include <logos/sdk/cbor.hpp>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <random>
#include <utility>

#include <fcntl.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <stdlib.h>
#elif defined(__linux__)
#include <sys/random.h>
#endif

namespace blockchain_ui_backend {

std::array<std::uint8_t, 16> generate_csprng_request_id() {
    std::array<std::uint8_t, 16> out{};
#if defined(__APPLE__)
    arc4random_buf(out.data(), out.size());
    return out;
#elif defined(__linux__)
    std::size_t filled = 0;
    while (filled < out.size()) {
        const ssize_t n = ::getrandom(out.data() + filled, out.size() - filled, 0);
        if (n > 0) {
            filled += static_cast<std::size_t>(n);
        } else {
            break;
        }
    }
    if (filled == out.size()) return out;
#endif
    // Portable fallback using /dev/urandom, then std::random_device
    std::ifstream urand("/dev/urandom", std::ios::binary);
    if (urand.read(reinterpret_cast<char*>(out.data()), static_cast<std::streamsize>(out.size()))) {
        return out;
    }
    std::random_device rd;
    for (std::size_t i = 0; i < out.size(); i += 4u) {
        const std::uint32_t v = rd();
        out[i + 0u] = static_cast<std::uint8_t>((v >> 24u) & 0xffu);
        out[i + 1u] = static_cast<std::uint8_t>((v >> 16u) & 0xffu);
        out[i + 2u] = static_cast<std::uint8_t>((v >> 8u) & 0xffu);
        out[i + 3u] = static_cast<std::uint8_t>(v & 0xffu);
    }
    return out;
}

PendingSpendStore::PendingSpendStore(std::optional<std::string> state_dir) {
    if (state_dir && !state_dir->empty()) {
        std::string p = *state_dir;
        if (p.back() != '/') p.push_back('/');
        p += "pending_spends.cbor";
        file_path_ = std::move(p);
    }
}

std::vector<PendingSpendRecord> PendingSpendStore::load() const {
    if (!file_path_) return {};
    std::ifstream in(*file_path_, std::ios::binary);
    if (!in) return {};

    std::vector<std::uint8_t> bytes((std::istreambuf_iterator<char>(in)),
                                    std::istreambuf_iterator<char>());
    if (bytes.empty()) return {};

    namespace cbor = ::logos::sdk::cbor;
    auto dec = cbor::decode(bytes);
    if (!dec || dec->kind() != cbor::Kind::Array) return {};

    std::vector<PendingSpendRecord> out;
    out.reserve(dec->items().size());
    for (const auto& item : dec->items()) {
        if (item.kind() != cbor::Kind::Map) continue;
        PendingSpendRecord r;
        if (const auto* v = item.find("request_id_hex"); v && v->kind() == cbor::Kind::Text) {
            r.request_id_hex = std::string(v->text_view());
        }
        if (const auto* v = item.find("kind"); v && v->kind() == cbor::Kind::Text) {
            r.kind = std::string(v->text_view());
        }
        if (const auto* v = item.find("recipient_hex"); v && v->kind() == cbor::Kind::Text) {
            r.recipient_hex = std::string(v->text_view());
        }
        if (const auto* v = item.find("amount_lepta"); v && v->kind() == cbor::Kind::Text) {
            r.amount_lepta = std::string(v->text_view());
        }
        if (const auto* v = item.find("status"); v && v->kind() == cbor::Kind::Text) {
            r.status = std::string(v->text_view());
        }
        if (const auto* v = item.find("tx_hash_hex"); v && v->kind() == cbor::Kind::Text) {
            r.tx_hash_hex = std::string(v->text_view());
        }
        if (const auto* v = item.find("uncertain"); v && v->kind() == cbor::Kind::Bool) {
            r.uncertain = v->as_bool();
        }
        if (const auto* v = item.find("warning_message"); v && v->kind() == cbor::Kind::Text) {
            r.warning_message = std::string(v->text_view());
        }
        if (const auto* v = item.find("created_at_ms"); v && v->kind() == cbor::Kind::Uint) {
            r.created_at_ms = v->arg();
        }
        if (r.request_id_hex.size() == 32u && !r.kind.empty()) {
            out.push_back(std::move(r));
        }
    }
    return out;
}

bool PendingSpendStore::save(const std::vector<PendingSpendRecord>& records) const {
    if (!file_path_) return true;

    namespace cbor = ::logos::sdk::cbor;
    std::vector<cbor::Value> arr;
    arr.reserve(records.size());
    for (const auto& r : records) {
        std::vector<cbor::Entry> entries;
        entries.reserve(9);
        entries.push_back({cbor::Value::text("request_id_hex"), cbor::Value::text(r.request_id_hex)});
        entries.push_back({cbor::Value::text("kind"), cbor::Value::text(r.kind)});
        entries.push_back({cbor::Value::text("recipient_hex"), cbor::Value::text(r.recipient_hex)});
        entries.push_back({cbor::Value::text("amount_lepta"), cbor::Value::text(r.amount_lepta)});
        entries.push_back({cbor::Value::text("status"), cbor::Value::text(r.status)});
        entries.push_back({cbor::Value::text("tx_hash_hex"), cbor::Value::text(r.tx_hash_hex)});
        entries.push_back({cbor::Value::text("uncertain"), cbor::Value::boolean(r.uncertain)});
        entries.push_back({cbor::Value::text("warning_message"), cbor::Value::text(r.warning_message)});
        entries.push_back({cbor::Value::text("created_at_ms"), cbor::Value::uint(r.created_at_ms)});
        arr.push_back(cbor::Value::map(std::move(entries)));
    }

    const auto encoded = cbor::encode(cbor::Value::array(std::move(arr)));
    const std::string tmp_path = *file_path_ + ".tmp";
    // An uncertain spend must survive a crash or power loss, or the next start shows no warning
    // (G472, G763): the copy is synced before the rename and the directory after it. 0600, since
    // the records name recipients and amounts.
    const int fd = ::open(tmp_path.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return false;
    std::size_t off = 0;
    while (off < encoded.size()) {
        const ssize_t n = ::write(fd, encoded.data() + off, encoded.size() - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            ::close(fd);
            return false;
        }
        off += static_cast<std::size_t>(n);
    }
    if (::fsync(fd) != 0) {
        ::close(fd);
        return false;
    }
    if (::close(fd) != 0) return false;
    if (std::rename(tmp_path.c_str(), file_path_->c_str()) != 0) return false;
    const auto slash = file_path_->find_last_of('/');
    const std::string dir = (slash == std::string::npos) ? std::string(".") : file_path_->substr(0, slash + 1);
    const int dfd = ::open(dir.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dfd < 0) return false;
    const bool synced = (::fsync(dfd) == 0);
    ::close(dfd);
    return synced;
}

}  // namespace blockchain_ui_backend
