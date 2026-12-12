import Foundation
import Testing
@testable import PiKit

@Suite("ConnectionHealth")
struct ConnectionHealthTests {
    @Test("Relay ausserhalb des Heimnetzs: Heimnetz immer erreichbar (Mobilfunk genuegt)")
    func nonLocalAlwaysReachable() {
        let h = ConnectionHealth(relay: .ready,
                                 network: NetPath(satisfied: true, usesLAN: false),
                                 relayIsLocal: false)
        #expect(h.isHomeReachable)
    }

    @Test("Relay im Heimnetz: erreichbar nur ueber WLAN oder VPN, nicht ueber Mobilfunk")
    func localNeedsHomePath() {
        let lan = ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: true), relayIsLocal: true)
        #expect(lan.isHomeReachable)

        let vpn = ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: false, usesVPN: true), relayIsLocal: true)
        #expect(vpn.isHomeReachable)

        let wlan = ConnectionHealth(relay: .ready, network: NetPath(satisfied: true, usesLAN: false), relayIsLocal: true)
        #expect(!wlan.isHomeReachable, "Mobilfunk ohne VPN erreicht ein lokales Relay nicht")
    }

    @Test("Ohne gemessenen Netzpfad gilt fuer ein lokales Relay: nicht erreichbar")
    func localUnknownNetwork() {
        let h = ConnectionHealth(relay: .ready, network: nil, relayIsLocal: true)
        #expect(!h.isHomeReachable)
    }

    @Test("isRelayReady folgt dem Relay-Zustand")
    func relayReadyFollowsState() {
        #expect(ConnectionHealth(relay: .ready).isRelayReady)
        #expect(!ConnectionHealth(relay: .connecting).isRelayReady)
        #expect(!ConnectionHealth(relay: .idle).isRelayReady)
        #expect(!ConnectionHealth(relay: .offline(reason: "x")).isRelayReady)
        #expect(!ConnectionHealth(relay: .refused(reason: "x")).isRelayReady)
    }

    @Test("Feld pushRegistered und Latenz bleiben erhalten")
    func fieldsRoundTrip() {
        let h = ConnectionHealth(relay: .ready, pushRegistered: true, latencyMillis: 42)
        #expect(h.pushRegistered)
        #expect(h.latencyMillis == 42)
        #expect(h.gateway == .unknown)
    }

    @Test("Duration wird in ganze Millisekunden umgesetzt")
    func durationWirdInMillisekundenUmgesetzt() {
        #expect(Duration.seconds(0).milliseconds == 0)
        #expect(Duration.milliseconds(123).milliseconds == 123)
        #expect(Duration.seconds(2).milliseconds == 2000)
        // 1500 Mikrosekunden = 1,5 ms; abgerundet 1.
        #expect(Duration.microseconds(1500).milliseconds == 1)
    }
}
