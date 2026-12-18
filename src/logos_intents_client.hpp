#ifndef LOGOS_BLOCKCHAIN_UI_LOGOS_INTENTS_CLIENT_HPP
#define LOGOS_BLOCKCHAIN_UI_LOGOS_INTENTS_CLIENT_HPP

#include "intents_client_iface.hpp"

#include <logos/sdk/consumer.hpp>
#include <logos/sdk/provider.hpp>

#include <atomic>
#include <cstdint>

namespace blockchain_ui_backend {

// Least-privilege `IIntentsClient` over an on-demand `RouteLease` to `intents_module`
// (`Q-B2-3` / `B2-C5`). Requests ONLY `IntentsModuleClient::method_root_invoke_intent`,
// makes ZERO Runtime Control calls during module init, and never holds lifecycle authority.
class LogosIntentsClient final : public IIntentsClient {
public:
    explicit LogosIntentsClient(const ::logos::sdk::Services& services,
                                std::uint64_t call_timeout_ms = 10000u);
    ~LogosIntentsClient() override;

    void close() noexcept;

    ClientResult<RestartIntentDto> invoke_restart_blockchain_intent() override;

private:
    ::logos::sdk::RouteSet route_set_;
    ::logos::sdk::RouteLease lease_;
    std::uint64_t timeout_ms_;
    std::atomic<bool> closed_{false};
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_LOGOS_INTENTS_CLIENT_HPP
