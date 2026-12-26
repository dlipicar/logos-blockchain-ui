// tests/test_route_lease.cpp: `LogosBlockchainClient` on the SDK's lease (logos-sdk-cpp `RouteLease`; logos-sdk-common
// docs/ROUTE-LEASE.md), against a Runtime Control whose routes end (route_lease_mock.hpp). Proves:
// - R2, R4: a call ahead of the route's expiry renews first and runs on the same handle, which lives on past its first
//   end; after the route's end the next call opens a new route. A call whose wait is longer than the handle has left
//   renews first (R8).
// - R7: a call refused with NOT_AUTHORISED or NOT_READY runs once more on another handle; a spend answered
//   TRANSPORT_ERROR is never sent again.
// - R6: the chain's events only listen. They are subscribed once a call has opened the route (none at init); then
//   the client's tick renews the lease. The three subscriptions stay on the handle, and the lease carries them when it
//   has another one. One refused is made again at a later tick.
// - A closed client stops its tick, ends its subscriptions and closes its route.
#include "blockchain_module_client.hpp"
#include "logos_blockchain_client.hpp"
#include "route_lease_mock.hpp"

#include <atomic>
#include <iostream>

namespace {

using namespace route_lease_mock;
using blockchain_ui_backend::LeaseSetup;
using blockchain_ui_backend::LogosBlockchainClient;

int g_failures = 0;
int g_checks = 0;

#define CHECK(cond)                                                                      \
    do {                                                                                 \
        ++g_checks;                                                                      \
        if (!(cond)) {                                                                   \
            std::cerr << "FAIL [" << __FILE__ << ":" << __LINE__ << "]: " #cond << "\n"; \
            ++g_failures;                                                                \
        }                                                                                \
    } while (0)

constexpr std::string_view kDigest = "fork_digest";
constexpr std::string_view kTransfer = "transfer_funds";
constexpr std::string_view kNewBlock = "blockchain.new_block_event";

LeaseSetup setupOn(Stage& st, std::uint64_t tick_ms = 5) {
    return LeaseSetup{[&st] { return st.route_set(); }, st.clock(), tick_ms};
}

Answer digest() {
    ::blockchain::Fork_digest_response r;
    ::blockchain::Fork_digest_response_AR_Ok a;
    a.fork_digest.fill(7);
    r.arm = a;
    return ok(r);
}

Answer digestOnly(std::string_view m, std::size_t) { return m == kDigest ? digest() : fail(LOGOS_ERR_MODULE); }

std::vector<std::size_t> ranOn(Stage& st, std::string_view method) { return st.rc.handles_with(method); }

void test_calls_follow_the_lease() {
    std::cout << "[lease] Calls renew ahead of the expiry, and open a new route after its end (R2, R4, R8)...\n";
    {
        Stage st(60'000);
        st.rc.set_respond(digestOnly);
        LogosBlockchainClient client(::logos::sdk::Services{}, 1000u, setupOn(st));
        CHECK(client.fork_digest().ok());
        CHECK(st.rc.establishes.load() == 1);
        st.rc.advance(56'000);  // 4 s left: due
        CHECK(client.fork_digest().ok());
        CHECK(st.rc.renews.load() == 1);
        st.rc.advance(10'000);  // past the handle's first end, which the renewal has moved
        CHECK(client.fork_digest().ok());
        CHECK(st.rc.renews.load() == 1);
        CHECK(st.rc.handle_count() == 1);
        CHECK(st.rc.handle(0).count(kDigest) == 3);
        st.rc.advance(120'000);  // past the end, unused: a new route
        CHECK(client.fork_digest().ok());
        CHECK(st.rc.establishes.load() == 2);
        CHECK(ranOn(st, kDigest) == (std::vector<std::size_t>{0, 1}));
    }
    {
        Stage st(600'000);  // due at 60 s left
        st.rc.set_respond(digestOnly);
        LogosBlockchainClient client(::logos::sdk::Services{}, 100'000u, setupOn(st));
        CHECK(client.fork_digest().ok());
        st.rc.advance(500'000);  // 100 s left: less than the call's 100 s and the wait's 2 s more
        CHECK(client.fork_digest().ok());
        CHECK(st.rc.renews.load() == 1);
        CHECK(st.rc.handle_count() == 1);
        CHECK(st.rc.handle(0).count(kDigest) == 2);
    }
}

void test_retry_only_what_never_ran() {
    std::cout << "[lease] Once more on another handle only when the call never reached the provider (R7)...\n";
    {
        Stage st(60'000);
        std::atomic<int> asked{0};
        st.rc.set_respond([&asked](std::string_view m, std::size_t) {
            if (m != kDigest) return fail(LOGOS_ERR_MODULE);
            return asked.fetch_add(1) == 2 ? fail(LOGOS_ERR_NOT_READY) : digest();
        });
        LogosBlockchainClient client(::logos::sdk::Services{}, 1000u, setupOn(st));
        CHECK(client.fork_digest().ok());
        st.rc.handle(0).code.store(LOGOS_ERR_NOT_AUTHORISED);  // refused at its preparation: once more, on 1
        CHECK(client.fork_digest().ok());
        st.rc.advance(56'000);  // renewed: 1 answers NOT_READY, then 2
        CHECK(client.fork_digest().ok());
        CHECK(ranOn(st, kDigest) == (std::vector<std::size_t>{0, 1, 2}));
        CHECK(st.rc.handle(1).count(kDigest) == 2);
        CHECK(st.rc.establishes.load() == 1);
    }
    {
        Stage st(60'000);
        st.rc.set_respond([](std::string_view, std::size_t) { return fail(LOGOS_ERR_TRANSPORT); });
        LogosBlockchainClient client(::logos::sdk::Services{}, 1000u, setupOn(st));
        blockchain_ui_backend::RequestId16 id{};
        id.fill(1);
        blockchain_ui_backend::Bytes32 key{};
        key.fill(2);
        auto r = client.transfer_funds(id, std::nullopt, key, {key}, key, 5);
        CHECK(!r.ok());
        CHECK(st.rc.handle(0).count(kTransfer) == 1);
        CHECK(ranOn(st, kTransfer) == std::vector<std::size_t>{0});
    }
}

void test_events_follow_the_lease() {
    std::cout << "[lease] The chain's events: the tick renews, and the lease carries them (R6)...\n";
    Stage st(60'000);
    st.rc.set_respond(digestOnly);
    st.rc.subscribe_code.store(LOGOS_ERR_NOT_READY);  // the first tries are refused
    LogosBlockchainClient client(::logos::sdk::Services{}, 1000u, setupOn(st));
    std::atomic<int> blocks{0};
    std::atomic<std::uint64_t> last_slot{0};
    blockchain_ui_backend::BlockchainEventSink sink;
    sink.on_new_block = [&](const blockchain_ui_backend::NewBlockEventDto& ev) {
        last_slot.store(ev.slot);
        blocks.fetch_add(1);
    };
    client.set_event_sink(sink);
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    CHECK(st.rc.establishes.load() == 0);  // nothing at init: the events wait for a call's route
    CHECK(client.fork_digest().ok());
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    CHECK(st.rc.handle(0).subscriptions() == 0);
    st.rc.subscribe_code.store(LOGOS_OK);  // a later tick makes them
    CHECK(eventually([&] { return st.rc.handle(0).subscriptions() == 3; }));
    CHECK(st.rc.handle(0).subscriptions(kNewBlock) == 1);

    ::blockchain::New_block_event ev;
    ev.slot = 11;
    st.rc.handle(0).deliver(kNewBlock, ok(ev).bytes);
    CHECK(eventually([&] { return blocks.load() == 1 && last_slot.load() == 11; }));

    // No call uses the route: the tick renews it once due. The handle lives on past its first end, and the
    // subscriptions with it.
    st.rc.advance(56'000);
    CHECK(eventually([&] { return st.rc.handle(0).ends_at.load() == kT0 + 116'000; }));
    st.rc.advance(10'000);
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    CHECK(st.rc.renews.load() == 1);
    CHECK(st.rc.handle_count() == 1);
    CHECK(st.rc.handle(0).subscriptions() == 3);
    ev.slot = 12;
    st.rc.handle(0).deliver(kNewBlock, ok(ev).bytes);
    CHECK(eventually([&] { return blocks.load() == 2 && last_slot.load() == 12; }));

    // The next renewal makes a new handle beside the live one: the subscriptions move to it.
    st.rc.replace_next(0);
    st.rc.advance(46'000);
    CHECK(eventually([&] { return st.rc.handle(1).subscriptions() == 3 && st.rc.handle(0).subscriptions() == 0; }));
    CHECK(st.rc.renews.load() == 2);
    st.rc.handle(0).end(LOGOS_ERR_NOT_AUTHORISED);
    ev.slot = 13;
    st.rc.handle(1).deliver(kNewBlock, ok(ev).bytes);
    CHECK(eventually([&] { return blocks.load() == 3 && last_slot.load() == 13; }));

    // The end of the handle in use, while its route lives: the lease makes another one and carries them there.
    st.rc.handle(1).end(LOGOS_ERR_TRANSPORT);
    CHECK(eventually([&] { return st.rc.handle(2).subscriptions() == 3; }));
    ev.slot = 14;
    st.rc.handle(2).deliver(kNewBlock, ok(ev).bytes);
    CHECK(eventually([&] { return blocks.load() == 4 && last_slot.load() == 14; }));

    // Their own end, on a handle that lives: a later tick makes them again on the same one.
    st.rc.handle(2).end_subscriptions(LOGOS_ERR_NOT_AUTHORISED);
    CHECK(eventually([&] { return st.rc.handle(2).subscriptions() == 3; }));
    CHECK(st.rc.handle_count() == 3);
    ev.slot = 15;
    st.rc.handle(2).deliver(kNewBlock, ok(ev).bytes);
    CHECK(eventually([&] { return blocks.load() == 5 && last_slot.load() == 15; }));
    CHECK(st.rc.establishes.load() == 1);

    client.close();
    CHECK(st.rc.handle(2).subscriptions() == 0);
    CHECK(st.rc.closes.load() == 1);
    const int renews = st.rc.renews.load();
    st.rc.advance(56'000);
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    CHECK(st.rc.renews.load() == renews);  // the tick stopped
}

void test_closed() {
    std::cout << "[lease] A closed client closes its route and calls nothing...\n";
    Stage st(60'000);
    st.rc.set_respond(digestOnly);
    LogosBlockchainClient client(::logos::sdk::Services{}, 1000u, setupOn(st));
    CHECK(client.fork_digest().ok());
    client.close();
    CHECK(st.rc.closes.load() == 1);
    CHECK(!client.fork_digest().ok());
    CHECK(st.rc.handle(0).count(kDigest) == 1);
    CHECK(st.rc.establishes.load() == 1);
}

}  // namespace

int main() {
    test_calls_follow_the_lease();
    test_retry_only_what_never_ran();
    test_events_follow_the_lease();
    test_closed();
    if (g_failures != 0) {
        std::cerr << "BLOCKCHAIN_ROUTE_LEASE_TESTS_FAILED: " << g_failures << " of " << g_checks << " checks\n";
        return 1;
    }
    std::cout << "BLOCKCHAIN_ROUTE_LEASE_TESTS_OK (" << g_checks << " checks passed)\n";
    return 0;
}
