import Foundation
import Testing
@testable import PiKit

@MainActor
private func eventually(_ what: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("nicht eingetreten: \(what)")
    throw CancellationError()
}

@MainActor
@Suite struct PiClientTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func pairsListsSessionsLoadsHistoryAndPrompts() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        #expect(!client.isPaired)

        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }
        #expect(relay.helloTokens == ["tok"])

        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        #expect(session.info.title == "Test")
        #expect(session.info.shortCwd == "~/src/app")

        client.open(session.id)
        try await eventually("History geladen") { !session.chat.loading }
        #expect(session.chat.items.map(\.id) == ["e-e1"])

        try await client.prompt("zweite Frage", to: session.id)
        #expect(relay.prompts == ["zweite Frage"])
        try await eventually("Prompt im Chat") { session.chat.items.map(\.id) == ["e-e1", "e-e2"] }

        await #expect(throws: PiError.self) { try await client.abort(session.id) }

        // Das Token ist verbraucht; ein zweiter Client mit demselben Speicher
        // meldet sich ohne Token an.
        client.disconnect()
        let again = PiClient(store: store, connector: relay, deviceLabel: "test")
        #expect(again.isPaired)
        again.connect()
        try await eventually("wieder verbunden") { again.state == .ready }
        #expect(relay.helloTokens == ["tok", ""])
        again.disconnect()
    }

    @Test func invalidTokenIsRefusedWithoutRetry() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "falsch"))
        try await eventually("abgelehnt") {
            if case .refused = client.state { return true } else { return false }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(relay.sockets.count == 1)
    }

    @Test func unpairForgetsEverything() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }
        await client.unpair()
        #expect(!client.isPaired)
        #expect(client.sessions.isEmpty)
        #expect(try store.read("relay") == nil)
        #expect(try store.read("device-key") == nil)
    }
}
