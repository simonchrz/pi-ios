import Foundation
import Testing
@testable import PiKit

// MARK: - PushGateway-Tests (docs/gateway.md im PiRC-Repo)

/// Transport, der die Anfrage aufzeichnet und eine feste Antwort liefert.
private final class MockTransport: PushGatewayTransport, @unchecked Sendable {
    var lastURL: URL?
    var lastJSON: [String: String]?
    let status: Int
    let body: Data
    var thrown: Error?

    init(status: Int, body: Data = Data(), thrown: Error? = nil) {
        self.status = status
        self.body = body
        self.thrown = thrown
    }

    func post(_ url: URL, json: [String: String]) async throws -> (status: Int, body: Data) {
        lastURL = url
        lastJSON = json
        if let thrown { throw thrown }
        return (status, body)
    }

    func get(_ url: URL) async throws -> (status: Int, body: Data) {
        lastURL = url
        if let thrown { throw thrown }
        return (status, body)
    }
}

private let sampleToken = Data([0x0a, 0xbb, 0xff, 0x01, 0x23, 0x45, 0x67, 0x89])

@Suite("Push-Gateway-Registrierung")
struct PushGatewayTests {

    @Test("Gelungene Registrierung liefert das Handle")
    func success() async throws {
        let transport = MockTransport(status: 200, body: Data(#"{"handle":"abc-123"}"#.utf8))
        let gateway = PushGateway(baseURL: URL(string: "https://push.example.com")!,
                                  app: "de.simonchrz.pi-ios", version: "1.0", transport: transport)

        let handle = try await gateway.register(token: sampleToken, environment: "development")

        #expect(handle.value == "abc-123")
    }

    @Test("Adresse und Body sind aufgebaut wie in docs/gateway.md")
    func requestShape() async throws {
        let transport = MockTransport(status: 200, body: Data(#"{"handle":"h"}"#.utf8))
        let gateway = PushGateway(baseURL: URL(string: "https://push.example.com/base")!,
                                  app: "de.simonchrz.pi-ios", version: "2.1", transport: transport)

        _ = try await gateway.register(token: sampleToken, environment: "production")

        #expect(transport.lastURL?.path == "/base/v1/register")
        #expect(transport.lastJSON?["platform"] == "apns")
        #expect(transport.lastJSON?["environment"] == "production")
        #expect(transport.lastJSON?["app"] == "de.simonchrz.pi-ios")
        #expect(transport.lastJSON?["version"] == "2.1")
        // APNs-Token als Kleinschreib-Hex.
        #expect(transport.lastJSON?["token"] == "0abbff0123456789")
    }

    @Test("Nur der Aktivitäts-Token bekommt kind=activity, der Geräte-Token bleibt ohne")
    func tokenKind() async throws {
        let transport = MockTransport(status: 200, body: Data(#"{"handle":"h"}"#.utf8))
        let gateway = PushGateway(baseURL: URL(string: "https://push.example.com")!,
                                  app: "de.simonchrz.pi-ios", version: "1", transport: transport)

        _ = try await gateway.register(token: sampleToken, environment: "development")
        // Kein kind ist der Gateway-Standard (Gerät); die Registrierung
        // bleibt damit unverändert wie bisher.
        #expect(transport.lastJSON?["kind"] == nil)

        _ = try await gateway.register(token: sampleToken, environment: "development", kind: .activity)
        #expect(transport.lastJSON?["kind"] == "activity")
    }

    @Test("400 meldet die Ablehnung mit dem Gateway-Grund")
    func notAllowed() async {
        let transport = MockTransport(status: 400, body: Data(#"{"error":"app nicht erlaubt"}"#.utf8))
        let gateway = PushGateway(baseURL: URL(string: "https://push.example.com")!,
                                  app: "de.simonchrz.pi-ios", version: "1", transport: transport)

        await #expect(throws: PushGatewayError.notAllowed("app nicht erlaubt")) {
            _ = try await gateway.register(token: sampleToken, environment: "development")
        }
    }

    @Test("429 bremst, 503 und 404/410 sind eigene Fälle")
    func otherStatuses() async {
        let rate = PushGateway(baseURL: URL(string: "https://x.test")!, app: "a", version: "1",
                               transport: MockTransport(status: 429))
        await #expect(throws: PushGatewayError.rateLimited) {
            _ = try await rate.register(token: sampleToken, environment: "development")
        }

        let gone = PushGateway(baseURL: URL(string: "https://x.test")!, app: "a", version: "1",
                               transport: MockTransport(status: 410))
        await #expect(throws: PushGatewayError.gone) {
            _ = try await gone.register(token: sampleToken, environment: "development")
        }

        let down = PushGateway(baseURL: URL(string: "https://x.test")!, app: "a", version: "1",
                               transport: MockTransport(status: 503))
        await #expect(throws: PushGatewayError.self) {
            _ = try await down.register(token: sampleToken, environment: "development")
        }
    }

    @Test("Ein 200 ohne Handle zählt als nicht erreichbar, nicht als Erfolg")
    func missingHandle() async {
        let transport = MockTransport(status: 200, body: Data(#"{"nope":1}"#.utf8))
        let gateway = PushGateway(baseURL: URL(string: "https://x.test")!, app: "a", version: "1",
                                  transport: transport)

        await #expect(throws: PushGatewayError.self) {
            _ = try await gateway.register(token: sampleToken, environment: "development")
        }
    }

    @Test("Ein Netzwerkfehler wird weitergereicht, nicht verschluckt")
    func transportError() async {
        struct Boom: Error {}
        let transport = MockTransport(status: 0, thrown: Boom())
        let gateway = PushGateway(baseURL: URL(string: "https://x.test")!, app: "a", version: "1",
                                  transport: transport)

        await #expect(throws: Boom.self) {
            _ = try await gateway.register(token: sampleToken, environment: "development")
        }
    }
}

/// Die Ableitung der Gateway-Adresse aus der Relay-Adresse (Option C).
@Suite("Gateway-URL aus der Relay-URL abgeleitet")
struct PushGatewayURLTests {

    @Test("wss wird https, der Host bleibt, Port und Pfad fallen weg")
    func wssBecomesHttps() {
        let url = PushGatewayURL.from(relay: URL(string: "wss://relay.example.com:8443/v1alpha1")!)
        #expect(url?.scheme == "https")
        #expect(url?.host == "relay.example.com")
        #expect(url?.port == nil)
        #expect(!(url?.absoluteString.contains("v1alpha1") ?? true))
    }

    @Test("ws wird http auf dem Port des Gateways (Heimnetz, Gateway neben dem Relay)")
    func wsBecomesHttp() {
        let url = PushGatewayURL.from(relay: URL(string: "ws://relay.test:8443/v1alpha1")!)
        #expect(url?.absoluteString == "http://relay.test:8444")
    }

    @Test("Ein nicht-ws-Schema liefert nil")
    func nonWsSchemeIsNil() {
        #expect(PushGatewayURL.from(relay: URL(string: "https://relay.example.com")!) == nil)
    }
}

/// Die Gateway-Gesundheit ueber `/healthz`.
@Suite("Gateway-Health")
struct GatewayHealthTests {
    private let baseURL = URL(string: "https://push.example.com")!

    private func gateway(_ transport: MockTransport) -> PushGateway {
        PushGateway(baseURL: baseURL, app: "de.simonchrz.pi-ios", version: "1.0", transport: transport)
    }

    @Test("200 heisst gesund, und es wird /healthz gefragt")
    func healthy() async {
        let transport = MockTransport(status: 200)
        let status = await gateway(transport).health()
        #expect(status == .healthy)
        #expect(transport.lastURL?.path == "/healthz")
    }

    @Test("Ein Status ungleich 200 wird als unhealthy gemeldet")
    func unhealthy() async {
        let transport = MockTransport(status: 503)
        let status = await gateway(transport).health()
        #expect(status == .unhealthy(status: 503))
    }

    @Test("Ein Netzwerkfehler wird zu unreachable (health wirft nicht)")
    func unreachable() async {
        struct Boom: Error {}
        let transport = MockTransport(status: 200, thrown: Boom())
        let status = await gateway(transport).health()
        #expect(status == .unreachable)
    }
}