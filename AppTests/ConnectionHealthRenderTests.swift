import PiKit
import SwiftUI
import Testing
@testable import pi

/// Der Bereich „Verbindung“ läuft wirklich durch SwiftUI: jeder Gateway-
/// Zustand, Latenz ja/nein, Heimnetz erreichbar/nicht/ungeprüft und lokales
/// versus fremdes Relay. Wie die anderen Render-Tests ein Absturz-Fänger;
/// die Regeln hinter den Werten stehen in `ConnectionHealthTests` (PiKit).
@MainActor
@Suite struct ConnectionHealthRenderTests {
    /// Feste Zustände, die alle Anzeige-Zweige abdecken.
    nonisolated static let samples: [ConnectionHealth] = [
        // Lokales Relay im WLAN, gesundes Gateway, gemessene Latenz.
        ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: true),
                         pushRegistered: true, relayIsLocal: true, latencyMillis: 42,
                         gateway: .healthy),
        // Mobilfunk, Gateway nicht erreichbar, noch keine Latenz.
        ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: false),
                         pushRegistered: false, relayIsLocal: true, latencyMillis: nil,
                         gateway: .unreachable),
        // Fremdes Relay: keine Heimnetz-Zeile, Gateway nicht eingerichtet.
        ConnectionHealth(relay: .ready, network: nil, pushRegistered: false,
                         relayIsLocal: false, latencyMillis: nil, gateway: .notConfigured),
        // VPN, Gateway meldet Fehler, hohe Latenz.
        ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: false, usesVPN: true),
                         pushRegistered: true, relayIsLocal: true, latencyMillis: 1500,
                         gateway: .unhealthy(status: 503)),
        // Noch nichts geprüft: Gateway und Netz unbekannt.
        ConnectionHealth(relay: .ready, network: nil, pushRegistered: false,
                         relayIsLocal: true, latencyMillis: nil, gateway: .unknown),
    ]

    /// Der Bereich steht in einem `Form` (wie in den Einstellungen); die
    /// feste Höhe hält das Zeichnen begrenzt.
    @discardableResult
    static func render(_ health: ConnectionHealth, dynamicType: DynamicTypeSize = .large) -> CGSize {
        MarkdownRenderTests.render(
            Form { ConnectionHealthView(health: health) }.frame(height: 600),
            dynamicType: dynamicType)
    }

    @Test(arguments: samples)
    func jederZustandRendert(_ health: ConnectionHealth) {
        let size = Self.render(health)
        #expect(size.width <= MarkdownRenderTests.width + 0.5)
        #expect(size.height > 0)
    }

    /// Größte Schrift (Accessibility): die Zeilen bleiben zeichnet.
    @Test func grosseSchriftRendert() {
        let size = Self.render(Self.samples[0], dynamicType: .accessibility5)
        #expect(size.width <= MarkdownRenderTests.width + 0.5)
        #expect(size.height > 0)
    }
}