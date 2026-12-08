import Foundation
import Testing
@testable import PiKit

@Suite struct NetworkGateTests {
    let wifi = NetPath(satisfied: true, usesLAN: true)
    let cellular = NetPath(satisfied: true, usesLAN: false)
    let none = NetPath(satisfied: false, usesLAN: false)

    @Test func ohneNetzRuhtEs() {
        #expect(NetworkGate.decide(previous: wifi, current: none, relayIsLocal: true, ready: true)
                == .pause(reason: NetworkGate.noNetwork))
    }

    @Test func mobilfunkReichtNichtFürsHeimnetz() {
        #expect(NetworkGate.decide(previous: wifi, current: cellular, relayIsLocal: true, ready: true)
                == .pause(reason: NetworkGate.noLAN))
        #expect(NetworkGate.decide(previous: wifi, current: cellular, relayIsLocal: false, ready: false) == .reconnect)
    }

    @Test func zurückImWLANSofortVerbinden() {
        #expect(NetworkGate.decide(previous: cellular, current: wifi, relayIsLocal: true, ready: false) == .reconnect)
        #expect(NetworkGate.decide(previous: none, current: wifi, relayIsLocal: false, ready: false) == .reconnect)
    }

    @Test func stehendeVerbindungBleibt() {
        #expect(NetworkGate.decide(previous: cellular, current: wifi, relayIsLocal: false, ready: true) == .none)
        #expect(NetworkGate.decide(previous: wifi, current: wifi, relayIsLocal: true, ready: false) == .none)
    }

    @Test func lokaleAdressen() {
        for local in ["ws://192.168.178.69:8443/v1alpha1", "ws://10.0.0.2", "ws://172.20.1.1", "ws://169.254.3.4",
                      "ws://localhost:8443", "ws://mac.local:8443", "wss://pi.fritz.box", "ws://[fd00::1]:8443"] {
            #expect(NetworkGate.isLocal(URL(string: local)!), "\(local)")
        }
        for remote in ["wss://relay.pirc.dev", "ws://172.32.0.1", "ws://8.8.8.8", "wss://[2001:db8::1]"] {
            #expect(!NetworkGate.isLocal(URL(string: remote)!), "\(remote)")
        }
    }
}
