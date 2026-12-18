#include "logos_intents_client.hpp"

#include "intents_module_client.hpp"

#include <logos/sdk/cbor.hpp>
#include <logos/sdk/codec.hpp>

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <string>
#include <type_traits>
#include <utility>
#include <variant>
#include <vector>

namespace blockchain_ui_backend {

namespace {

using namespace ::logos::sdk;
using ::logos::client::IntentsModuleClient;

constexpr const char* kRestartIntentName = "basecamp.apps.open";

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

std::string intents_error_code_to_str(::intents::Error_code code) {
    auto enc = ::logos::sdk::encode(code);
    if (!enc) return "failed";
    auto dec = ::logos::sdk::cbor::decode(*enc);
    if (!dec || dec->kind() != ::logos::sdk::cbor::Kind::Text) return "failed";
    return std::string(dec->text_view());
}

RouteRequest make_intents_invoke_route_request() {
    using C = IntentsModuleClient;
    RouteRequest req = C::route_request();
    req.access.methods = C::access({C::method_root_invoke_intent});
    // No event subscriptions needed; empty lists stay covered by any managed grant (Fable F1).
    req.access.subscribe_events = std::vector<std::array<std::uint8_t, 32>>{};
    req.access.publish_events = std::vector<std::array<std::uint8_t, 32>>{};
    return req;
}

std::vector<std::uint8_t> encode_restart_params_cbor() {
    using ::logos::sdk::cbor::Entry;
    using ::logos::sdk::cbor::Value;
    Value map = Value::map({
        Entry{Value::text("action"), Value::text("restart")},
        Entry{Value::text("module"), Value::text("blockchain_module")},
    });
    return ::logos::sdk::cbor::encode(map);
}

}  // namespace

LogosIntentsClient::LogosIntentsClient(const Services& services, std::uint64_t call_timeout_ms)
    : route_set_(RouteSet::create(services)), timeout_ms_(call_timeout_ms) {
    // Route opens lazily on the first invoke_restart_blockchain_intent() call (zero IPC in init).
    if (auto l = route_set_.lease(make_intents_invoke_route_request())) {
        lease_ = std::move(*l);
    }
}

LogosIntentsClient::~LogosIntentsClient() { close(); }

void LogosIntentsClient::close() noexcept {
    closed_.store(true, std::memory_order_release);
    lease_.close();
    route_set_.close();
}

ClientResult<RestartIntentDto> LogosIntentsClient::invoke_restart_blockchain_intent() {
    if (closed_.load(std::memory_order_acquire)) {
        return ClientResult<RestartIntentDto>::failure("not-ready", "blockchain_ui_backend is stopping");
    }

    ::intents::Invoke_intent_request req;
    req.intent = kRestartIntentName;
    req.params_cbor = encode_restart_params_cbor();

    auto r = lease_.call(
        [&](const Route& route) -> Result<::intents::Invoke_intent_response> {
            struct WaitState {
                std::mutex mu;
                std::condition_variable cv;
                bool done = false;
                Result<::intents::Invoke_intent_response> result =
                    unexpected(Failure(ErrorCode::Timeout, "intents_module call timed out"));
            };
            auto wait = std::make_shared<WaitState>();

            IntentsModuleClient client(route);
            auto prepared = client.prepare_invoke_intent(req, timeout_ms_, [wait](Result<::intents::Invoke_intent_response> resp) {
                {
                    std::lock_guard<std::mutex> lock(wait->mu);
                    wait->result = std::move(resp);
                    wait->done = true;
                }
                wait->cv.notify_one();
            });
            if (!prepared) return unexpected(std::move(prepared).error());
            if (auto sub = prepared->submit(); !sub) {
                prepared->release();
                return unexpected(std::move(sub).error());
            }

            const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms_ + 2000u);
            std::unique_lock<std::mutex> lock(wait->mu);
            while (!wait->done) {
                const auto now = std::chrono::steady_clock::now();
                if (closed_.load(std::memory_order_acquire) || now >= deadline) {
                    lock.unlock();
                    prepared->cancel();
                    prepared->release();
                    return closed_.load(std::memory_order_acquire)
                               ? unexpected(Failure(ErrorCode::Cancelled, "module shutting down"))
                               : unexpected(Failure(ErrorCode::Timeout, "intents_module call timed out"));
                }
                wait->cv.wait_until(lock, std::min(deadline, now + std::chrono::milliseconds(50)));
            }
            auto out = std::move(wait->result);
            lock.unlock();
            prepared->release();
            return out;
        },
        timeout_ms_ + 2000u);

    if (!r) {
        const bool unauth = (r.error().code == ErrorCode::NotAuthorised);
        return ClientResult<RestartIntentDto>::failure(sdk_error_code_to_str(r.error().code),
                                                       r.error().message.value_or(""), unauth);
    }

    return std::visit(
        [](const auto& arm) -> ClientResult<RestartIntentDto> {
            if constexpr (requires { arm.failure; }) {
                const std::string code = intents_error_code_to_str(arm.failure.code);
                const bool unauth = (arm.failure.code == ::intents::Error_code::Unauthorised);
                return ClientResult<RestartIntentDto>::failure(code, arm.failure.detail.value_or(""), unauth);
            } else {
                return ClientResult<RestartIntentDto>::success(RestartIntentDto{kRestartIntentName, arm.handle});
            }
        },
        r->arm);
}

}  // namespace blockchain_ui_backend
