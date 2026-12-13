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

    @Test("Jeder Zustand hat ein eigenes Wort und Symbol")
    func presentation() {
        #expect(PiActivityStatus.running.label == "pi arbeitet")
        #expect(PiActivityStatus.finished.label == "Fertig")
        #expect(PiActivityStatus.failed.label == "Fehlgeschlagen")
        #expect(PiActivityStatus.question.label == "Fragt")
        #expect(PiActivityStatus.running.symbol == "hourglass")
        #expect(PiActivityStatus.finished.symbol == "checkmark.circle.fill")
        #expect(PiActivityStatus.failed.symbol == "exclamationmark.triangle.fill")
        #expect(PiActivityStatus.question.symbol == "questionmark.circle.fill")
        // Symbole sind eindeutig, sonst verwechselt die Ansicht Zustände.
        let all = [PiActivityStatus.running, .finished, .failed, .question].map(\.symbol)
        #expect(Set(all).count == all.count)
    }

    @Test("Jeder Zustand hat ein kurzes Wort für die Compact-Insel")
    func compactPresentation() {
        #expect(PiActivityStatus.running.compactLabel == "läuft")
        #expect(PiActivityStatus.finished.compactLabel == "fertig")
        #expect(PiActivityStatus.failed.compactLabel == "Fehler")
        #expect(PiActivityStatus.question.compactLabel == "frage")
        // Kurz genug für die schmale Compact-Anzeige neben dem Symbol.
        for s in [PiActivityStatus.running, .finished, .failed, .question] {
            #expect(s.compactLabel.count <= 7)
        }
    }

    @Test("Ein unbekannter Schreibwert sieht in der Compact-Insel aus wie „läuft“")
    func unknownCompactLooksLikeRunning() {
        let c = PiActivityContentState(status: "irgenwas-neues")
        #expect(c.compactLabel == PiActivityStatus.running.compactLabel)
    }

    @Test("Ein unbekannter Schreibwert sieht aus wie „pi arbeitet“")
    func unknownLooksLikeRunning() {
        let c = PiActivityContentState(status: "irgenwas-neues")
        #expect(c.label == PiActivityStatus.running.label)
        #expect(c.symbol == PiActivityStatus.running.symbol)
    }

    @Test("Ein Push ohne Felder (altes Relay: {} zum Ende) lässt sich dekodieren")
    func decodesEmptyState() throws {
        let c = try JSONDecoder().decode(PiActivityContentState.self, from: Data("{}".utf8))
        #expect(c == PiActivityContentState(status: .running, detail: ""))
        let d = try JSONDecoder().decode(PiActivityContentState.self, from: Data(#"{"status":"failed"}"#.utf8))
        #expect(d == PiActivityContentState(status: .failed, detail: ""))
    }
}
