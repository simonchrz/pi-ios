import Foundation
import PiProto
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
@Suite struct PromptQueueTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    /// Ein gekoppelter Client mit offener Session, danach getrennt.
    private func offline(_ relay: FakeRelay, store: MemoryStore = MemoryStore()) async throws -> (PiClient, SessionState) {
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("History") { !session.chat.loading }
        client.disconnect()
        try await eventually("getrennt") { !client.state.isReady }
        return (client, session)
    }

    @Test func promptsWithoutConnectionWaitAndGoOutInOrder() async throws {
        let relay = FakeRelay()
        let (client, session) = try await offline(relay)

        try await client.prompt("eins", to: session.id)
        try await client.prompt("zwei", to: session.id)
        #expect(client.queuedPrompts(for: session.id) == 2)
        #expect(relay.prompts.isEmpty)
        // Im Chat stehen beide als ausstehend.
        #expect(session.chat.items.filter { $0.entryID == nil }.count == 2)

        client.connect()
        try await eventually("gesendet") { relay.prompts == ["eins", "zwei"] }
        try await eventually("Warteschlange leer") { client.queuedPrompts(for: session.id) == 0 }
        try await eventually("bestätigt") { !session.chat.items.contains { $0.entryID == nil } }
        client.disconnect()
    }

    @Test func discardingRemovesQueuedPrompts() async throws {
        let relay = FakeRelay()
        let (client, session) = try await offline(relay)
        try await client.prompt("weg damit", to: session.id)
        client.discardQueued(for: session.id)
        #expect(client.queuedPrompts(for: session.id) == 0)
        #expect(!session.chat.items.contains { $0.entryID == nil })
        client.connect()
        try await eventually("verbunden") { client.state.isReady && client.sessions.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(relay.prompts.isEmpty)
        client.disconnect()
    }

    @Test func rejectedQueuedPromptIsReported() async throws {
        let relay = FakeRelay()
        relay.rejectedPrompts = ["nein"]
        let (client, session) = try await offline(relay)
        try await client.prompt("nein", to: session.id)
        try await client.prompt("ja", to: session.id)
        client.connect()
        try await eventually("Fehler gemeldet") { session.queueError == "abgelehnt: nein" }
        // Der nächste geht trotzdem raus.
        try await eventually("Rest gesendet") { relay.prompts == ["ja"] }
        client.clearQueueError(for: session.id)
        #expect(session.queueError == nil)
        client.disconnect()
    }

    @Test func promptWhenConnectedWaitsForAFreshStart() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let (first, session) = try await offline(relay, store: store)
        let id = session.id
        _ = first

        // Wie eine Antwort aus einer Mitteilung: die App startet ohne Sessions.
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        #expect(client.sessions.isEmpty)
        async let sent: Void = client.promptWhenConnected("aus der Mitteilung", to: id, timeout: .seconds(3))
        client.connect()
        try await sent
        #expect(relay.prompts == ["aus der Mitteilung"])
        #expect(client.queuedPrompts(for: id) == 0)
        client.disconnect()
    }

    @Test func promptWhenConnectedGivesUpAfterTheTimeout() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let (first, session) = try await offline(relay, store: store)
        await #expect(throws: PiError.self) {
            try await first.promptWhenConnected("nie", to: session.id, timeout: .milliseconds(100))
        }
        // Aufgegeben heißt verworfen: auch nach dem Verbinden geht nichts raus.
        #expect(first.queuedPrompts(for: session.id) == 0)
        first.connect()
        try await eventually("verbunden") { first.state.isReady }
        try await Task.sleep(for: .milliseconds(100))
        #expect(relay.prompts.isEmpty)
        first.disconnect()
    }
}

@MainActor
@Suite struct NoticeEventTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func newNoticeOfAKnownSessionIsReported() async throws {
        let relay = FakeRelay()
        relay.notice = (3, .finished, "alt")
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        // Was beim ersten Kennenlernen schon da war, zählt nicht.
        #expect(client.latestNotice == nil)
        let id = try #require(client.sortedSessions.first?.id)

        relay.notice = (4, .question, "Weiter?")
        relay.announceAgain()
        try await eventually("gemeldet") { client.latestNotice == NoticeEvent(sessionID: id, number: 4, kind: .question) }

        // Dieselbe Nummer noch einmal angekündigt: nichts Neues.
        relay.announceAgain()
        try await Task.sleep(for: .milliseconds(50))
        #expect(client.latestNotice?.number == 4)
        client.disconnect()
    }
}
