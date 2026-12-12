import Foundation
import Testing
@testable import PiKit

// Die Verdrahtung der Verbindungs-Gesundheit in PiClient: die Gateway-Prüfung
// gegen /healthz und der Schnappschuss für die Ansicht.

/// Stub für den Gateway-Transport: festes Antwort-Verhalten, kein Netzwerk.
private final class StubGatewayTransport: PushGatewayTransport, @unchecked Sendable {
    enum Behavior { case ok, status(Int), fail }
    let behavior: Behavior
    init(_ behavior: Behavior) { self.behavior = behavior }
    func get(_ url: URL) async throws -> (status: Int, body: Data) {
        switch behavior {
        case .ok: return (200, Data())
        case .status(let s): return (s, Data())
        case .fail: throw URLError(.notConnectedToInternet)
        }
    }
    func post(_ url: URL, json: [String: String]) async throws -> (status: Int, body: Data) { (200, Data()) }
}

@MainActor
@Suite struct PiClientHealthTests {
    private let localRelay = URL(string: "ws://192.168.178.61:8443/v1alpha1")!

    @Test func OhneGatewayAdresseGiltSieAlsNichtEingerichtet() async throws {
        let client = PiClient(store: MemoryStore(), connector: FakeRelay(), deviceLabel: "test")
        #expect(client.pushGatewayURL == nil)
        await client.refreshGatewayHealth()
        #expect(client.gatewayStatus == .notConfigured)
    }

    @Test func GesundesGatewayLandetImSchnappschuss() async throws {
        let client = PiClient(store: MemoryStore(), connector: FakeRelay(), deviceLabel: "test")
        try client.pair(with: JoinLink(relay: localRelay, token: "tok"))
        #expect(client.connectionHealth.relayIsLocal)
        #expect(client.connectionHealth.gateway == .unknown)

        await client.refreshGatewayHealth(transport: StubGatewayTransport(.ok))
        #expect(client.gatewayStatus == .healthy)
        #expect(client.connectionHealth.gateway == .healthy)
    }

    @Test func GestörtesGatewayWirdAlsSolchesGemeldet() async throws {
        let client = PiClient(store: MemoryStore(), connector: FakeRelay(), deviceLabel: "test")
        try client.pair(with: JoinLink(relay: localRelay, token: "tok"))

        await client.refreshGatewayHealth(transport: StubGatewayTransport(.fail))
        #expect(client.gatewayStatus == .unreachable)

        await client.refreshGatewayHealth(transport: StubGatewayTransport(.status(503)))
        #expect(client.gatewayStatus == .unhealthy(status: 503))
    }
}