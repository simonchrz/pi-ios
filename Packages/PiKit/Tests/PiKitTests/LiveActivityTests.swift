import Foundation
import Testing
@testable import PiKit

/// Der Inhalt der Live Activity: der Vertrag App ⇄ pirc-Extension über die
/// Schreibwerte von `status` und die Form des Inhalts.
@Suite("Live-Aktivitäts-Inhalt")
struct LiveActivityTests {

    @Test("Die Status-Schreibwerte sind die der pirc-Extension")
    func wireValues() {
        #expect(PiActivityStatus.running.rawValue == "running")
        #expect(PiActivityStatus.finished.rawValue == "finished")
        #expect(PiActivityStatus.failed.rawValue == "failed")
        #expect(PiActivityStatus.question.rawValue == "question")
    }

    @Test("Ein unbekannter Schreibwert bleibt erhalten, state wird nil")
    func unknownStatus() {
        let c = PiActivityContentState(status: "spaeter-neu", detail: "x")
        #expect(c.state == nil)
        #expect(c.status == "spaeter-neu")
    }

    @Test("Der Inhalt übersteht eine Codable-Runde, wie der Push-Payload sie verlangt")
    func codableRoundTrip() throws {
        let c = PiActivityContentState(status: .question, detail: "pi fragt: Wann?")
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(PiActivityContentState.self, from: data) == c)
    }
}