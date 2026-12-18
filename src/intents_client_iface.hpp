#ifndef LOGOS_BLOCKCHAIN_UI_INTENTS_CLIENT_IFACE_HPP
#define LOGOS_BLOCKCHAIN_UI_INTENTS_CLIENT_IFACE_HPP

#include "blockchain_client_iface.hpp"

#include <string>

namespace blockchain_ui_backend {

// Result of routing a restart request through `intents_module` (`Q-B2-3` / `B2-C5`).
// Neither `blockchain_ui_view` nor `blockchain_ui_backend` holds direct Runtime Control
// lifecycle authority (`stop_module` / `start_module`).
struct RestartIntentDto {
    std::string intent;
    std::string handle;
};

class IIntentsClient {
public:
    virtual ~IIntentsClient() = default;

    // Submits a shell-mediated navigation/restart intent (`basecamp.apps.open` targeting
    // `blockchain_module`) through `intents_module`.
    virtual ClientResult<RestartIntentDto> invoke_restart_blockchain_intent() = 0;
};

}  // namespace blockchain_ui_backend

#endif  // LOGOS_BLOCKCHAIN_UI_INTENTS_CLIENT_IFACE_HPP
