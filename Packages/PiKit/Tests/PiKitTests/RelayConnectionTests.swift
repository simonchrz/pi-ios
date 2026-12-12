import Foundation
import Testing
@testable import PiKit

// Die Ping-Rundzeit fließt von der Socket über die Verbindung nach oben
// (lastRTT); später wird sie als Latenz in der Ansicht angezeigt.

@Suite("RelayConnection")
struct RelayConnectionTests {
    @MainActor @Test func pingRundzeitLandetInLastRTT() async throws {
        let relay = FakeRelay()
        relay.pingRTT = .milliseconds(123)
        var options = RelayConnection.Options(
            url: URL(string: "ws://relay.local")!,
            key: DeviceKey(),
            label: "test",
            software: "pi-ios-test"
        )
        // Damit der erste Ping nicht 25 s dauert.
        options.pingInterval = .milliseconds(20)
        let conn = RelayConnection(options: options, token: "tok", connector: relay)
        conn.start()
        defer { conn.stop() }

        var rtt: Duration?
        let deadline = ContinuousClock.now + .seconds(5)
        while rtt == nil && ContinuousClock.now < deadline {
            rtt = conn.lastRTT
            if rtt == nil { try? await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(rtt == .milliseconds(123))
    }
}