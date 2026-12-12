import Foundation
import Testing
@testable import PiKit

/// Die Live-Aktivitäts-Anmeldung von PiClient ans Relay
/// (RegisterActivity/UnregisterActivity).
@MainActor
@Suite struct PiClientActivityTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    /// Ein gekoppelter Client mit einer liven Test-Session ("s1").
    private func connected() async throws -> (client: PiClient, relay: FakeRelay, sessionID: String) {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        for _ in 0..<300 {
            if client.state == .ready, !client.sessions.isEmpty {
                guard let sessionID = client.sessions.keys.first else { break }
                return (client, relay, sessionID)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("nicht verbunden")
        throw CancellationError()
    }

    @Test("Die Aktivität wird beim Relay gemerkt und lokal behalten")
    func registersActivity() async throws {
        let (client, relay, sessionID) = try await connected()

        try await client.registerActivity(handle: PushHandle("gh_act"), for: sessionID)

        #expect(relay.activityHandles["s1"] == "gh_act")
        #expect(client.activityHandles[sessionID]?.value == "gh_act")
    }

    @Test("Erneutes Anmelden ersetzt den Handle")
    func registeringAgainReplaces() async throws {
        let (client, relay, sessionID) = try await connected()
        try await client.registerActivity(handle: PushHandle("gh_alt"), for: sessionID)

        try await client.registerActivity(handle: PushHandle("gh_neu"), for: sessionID)

        #expect(relay.activityHandles["s1"] == "gh_neu")
        #expect(client.activityHandles[sessionID]?.value == "gh_neu")
    }

    @Test("Die Abmeldung erreicht das Relay und nimmt das lokale Handle")
    func unregistersActivity() async throws {
        let (client, relay, sessionID) = try await connected()
        try await client.registerActivity(handle: PushHandle("gh_act"), for: sessionID)

        try await client.unregisterActivity(for: sessionID)

        #expect(relay.unregisteredActivities == ["s1"])
        #expect(client.activityHandles[sessionID] == nil)
    }

    @Test("Eine unbekannte Session wird beim Abmelden nicht zum Relay gebracht")
    func unregisterUnknownStaysLocal() async throws {
        let (client, relay, _) = try await connected()

        try await client.unregisterActivity(for: "gibt-es-nicht")

        #expect(relay.unregisteredActivities.isEmpty)
    }

    @Test("registerActivity für eine unbekannte Session wirft sessionGone")
    func registerUnknownThrows() async throws {
        let (client, _, _) = try await connected()

        do {
            try await client.registerActivity(handle: PushHandle("gh_act"), for: "gibt-es-nicht")
            Issue.record("erwartet sessionGone")
        } catch let error as PiError {
            #expect(error.code == .sessionGone)
        }
    }

    @Test("Ein Fehler des Relays (SESSION_NOT_FOUND) wird als PiError geworfen")
    func relayErrorSurfaces() async throws {
        let (client, relay, sessionID) = try await connected()
        relay.refuseActivity = true

        do {
            try await client.registerActivity(handle: PushHandle("gh_act"), for: sessionID)
            Issue.record("erwartet einen Fehler")
        } catch let error as PiError {
            #expect(error.code == .sessionNotFound)
        }
        #expect(client.activityHandles[sessionID] == nil)
    }
}