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

/// Liefert im enablePush-Flow ein festes Handle und zeichnet den Body auf.
private final class HandleTransport: PushGatewayTransport, @unchecked Sendable {
    var lastJSON: [String: String]?
    let handle: String
    init(handle: String) { self.handle = handle }
    func get(_ url: URL) async throws -> (status: Int, body: Data) { (200, Data()) }
    func post(_ url: URL, json: [String: String]) async throws -> (status: Int, body: Data) {
        lastJSON = json
        return (200, Data(#"{"handle":"\#(handle)"}"#.utf8))
    }
}

/// Die Push-Anbindung von PiClient ans Relay (RegisterPush/UnregisterPush und
/// die abgeleitete Gateway-Adresse).
@MainActor
@Suite struct PiClientPushTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func registriertUndEntferntDasHandle() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }

        try await client.registerPush(handle: PushHandle("gh_xyz"))
        #expect(relay.pushHandles == ["gh_xyz"])
        #expect(client.pushHandle?.value == "gh_xyz")

        try await client.unregisterPush()
        #expect(relay.unregisteredPushes == 1)
        #expect(client.pushHandle == nil)
    }

    @Test func gatewayAdresseWirdAusDerRelayAdresseAbgeleitet() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        #expect(client.pushGatewayURL == nil)  // noch nicht gekoppelt
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        // ws://relay.test:8443/v1alpha1 -> http://relay.test:8444 (Port des Gateways, kein Pfad)
        #expect(client.pushGatewayURL?.scheme == "http")
        #expect(client.pushGatewayURL?.host == "relay.test")
        #expect(client.pushGatewayURL?.port == 8444)
    }

    @Test func enablePushHoltDasHandleVomGatewayUndMeldetEsAnsRelay() async throws {
        let relay = FakeRelay()
        let transport = HandleTransport(handle: "gh_999")
        let gateway = PushGateway(baseURL: URL(string: "https://gw.test")!,
                                  app: "de.simonchrz.pi-ios", version: "1", transport: transport)
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }

        try await client.enablePush(apnsToken: Data([0x0a, 0xbb, 0xff, 0x01, 0x23, 0x45, 0x67, 0x89]),
                                    environment: "development", gateway: gateway)

        #expect(transport.lastJSON?["platform"] == "apns")
        #expect(transport.lastJSON?["environment"] == "development")
        #expect(transport.lastJSON?["token"] == "0abbff0123456789")
        #expect(relay.pushHandles == ["gh_999"])
        #expect(client.pushHandle?.value == "gh_999")
    }
}