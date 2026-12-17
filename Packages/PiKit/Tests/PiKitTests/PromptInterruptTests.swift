import Foundation
import PiProto
import Testing
@testable import PiKit

// promptInterrupting: Turn abbrechen, auf Ruhe warten, dann senden.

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
@Suite struct PromptInterruptTests {
    /// Ein gekoppelter Client mit geöffneter Session.
    private func ready(_ relay: FakeRelay) async throws -> (PiClient, SessionState) {
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: URL(string: "ws://relay.test:8443/v1alpha1")!, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("History") { !session.chat.loading }
        return (client, session)
    }

    @Test func brichtDenTurnAbUndSendetDanach() async throws {
        let relay = FakeRelay()
        relay.announceWorking = true
        relay.abortEndsTurn = true
        let (client, session) = try await ready(relay)
        #expect(session.info.working)

        try await client.promptInterrupting("anders machen", to: session.id)

        #expect(relay.aborts == 1)
        #expect(relay.prompts == ["anders machen"])
        #expect(!session.info.working)
        client.disconnect()
    }

    @Test func ruhendePiBekommtDenPromptOhneAbbruch() async throws {
        let relay = FakeRelay()
        let (client, session) = try await ready(relay)

        try await client.promptInterrupting("hallo", to: session.id)

        #expect(relay.aborts == 0)
        #expect(relay.prompts == ["hallo"])
        client.disconnect()
    }

    @Test func sendetNichtsWennPiWeiterarbeitet() async throws {
        let relay = FakeRelay()
        relay.announceWorking = true
        let (client, session) = try await ready(relay)

        await #expect(throws: PiError.self) {
            try await client.promptInterrupting("geht nicht raus", to: session.id, limit: .milliseconds(300))
        }

        #expect(relay.aborts == 1)
        #expect(relay.prompts.isEmpty)
        #expect(!session.chat.items.contains { $0.entryID == nil })
        client.disconnect()
    }
}
