import Foundation
import Testing
@testable import PiKit

/// Wie der Verlauf Tool-Aufrufe zeigt: Fragebögen in allen Zuständen, nie
/// rohes JSON, offen nie doppelt.
@Suite struct ToolDisplayTests {
    static let questions = """
    {"questions":[{"id":"variante","label":"Variante","prompt":"Welche Variante?","options":[
      {"label":"groß","value":"g"},{"label":"klein","value":"k"}]},
      {"id":"wann","prompt":"Wann?","options":[]}]}
    """

    static func display(_ name: String = "questionnaire", _ arguments: String = questions,
                        _ outcome: ToolOutcome?) -> ToolDisplay {
        ToolDisplay(name: name, arguments: arguments, outcome: outcome)
    }

    static func state(_ outcome: ToolOutcome?, tool: String = "questionnaire") -> QuestionnaireState? {
        if case .questionnaire(_, let state) = display(tool, questions, outcome) { state } else { nil }
    }

    // MARK: Fragebogen: Zustände

    @Test(arguments: ["questionnaire", "ask_user_question"])
    func beideFragebogenToolsWerdenErkannt(_ tool: String) {
        #expect(Self.state(nil, tool: tool) == .waiting)
    }

    @Test func offenZeigtNurDenHinweis() {
        // Die Fragen stehen in der Antwortkarte über dem Eingabefeld; im
        // Verlauf noch einmal wäre doppelt (Fehler vom 09.12.).
        let state = Self.state(nil)
        #expect(state == .waiting)
        #expect(state?.showsQuestions == false)
    }

    @Test func beantwortet() {
        let state = Self.state(ToolOutcome(text: "Variante: user selected: 2. klein\nQ2: user wrote: morgen", isError: false))
        #expect(state == .answered([.options([1]), .text("morgen")]))
        #expect(state?.showsQuestions == true)
        #expect(state?.answers.count == 2)
    }

    @Test func teilweiseBeantwortet() {
        let state = Self.state(ToolOutcome(text: "Q2: user wrote: morgen", isError: false))
        #expect(state == .answered([nil, .text("morgen")]))
    }

    @Test func abgebrochen() {
        let state = Self.state(ToolOutcome(text: "User cancelled the questionnaire\n", isError: false))
        #expect(state == .cancelled)
        #expect(state?.showsQuestions == true)
        #expect(state?.answers == [])
    }

    @Test func fehlerMitUndOhneText() {
        #expect(Self.state(ToolOutcome(text: "Error: UI not available", isError: true)) == .failed("Error: UI not available"))
        #expect(Self.state(ToolOutcome(text: " \n", isError: true)) == .failed("Fehlgeschlagen"))
        // Auch ein Fehler mit Abbruch-Text ist ein Fehler.
        #expect(Self.state(ToolOutcome(text: "User cancelled the questionnaire", isError: true))
            == .failed("User cancelled the questionnaire"))
    }

    @Test func fehlerZeigtKeineFragen() {
        // Ungültiger Aufruf (Qwen ließ options[].value weg), danach der
        // korrigierte: mit Optionen stand der Fragebogen doppelt da.
        #expect(Self.state(ToolOutcome(text: "Error: UI not available", isError: true))?.showsQuestions == false)
    }

    @Test func validierungsfehlerOhneArgumentJSON() {
        let text = """
        Validation failed for tool "questionnaire":
          - questions.0.options.0.value: missing
          - questions.0.options.1.value: missing

        Received arguments:
        {
          "questions": []
        }
        """
        #expect(Self.state(ToolOutcome(text: text, isError: true)) == .failed("""
        Validation failed for tool "questionnaire":
          - questions.0.options.0.value: missing
          - questions.0.options.1.value: missing
        """))
        // Nur „Received arguments“ ohne Fehlertext davor: wie leer.
        #expect(Self.state(ToolOutcome(text: "Received arguments:\n{}", isError: true)) == .failed("Fehlgeschlagen"))
    }

    @Test func unbekanntesErgebnisBleibtLesbar() {
        #expect(Self.state(ToolOutcome(text: "Antwort: klein", isError: false)) == .unparsed("Antwort: klein"))
        #expect(Self.state(ToolOutcome(text: "", isError: false)) == .unparsed(""))
    }

    @Test func antwortAusserhalbDerOptionenZähltNicht() {
        let state = Self.state(ToolOutcome(text: "Variante: user selected: 7. gibt es nicht", isError: false))
        #expect(state == .unparsed("Variante: user selected: 7. gibt es nicht"))
    }

    // MARK: Kein rohes JSON

    @Test(arguments: ["questionnaire", "ask_user_question"])
    func kaputterFragebogenWirdNormaleZeileOhneJSON(_ tool: String) {
        for arguments in [#"{"questions":[]}"#, #"{"questions":"x"}"#, "{}", #"{"questions":[{"#] {
            guard case .tool(let summary) = Self.display(tool, arguments, nil) else {
                Issue.record("\(arguments) ist kein Fragebogen")
                continue
            }
            #expect(!summary.hasPrefix("{"), "\(arguments) → \(summary)")
        }
    }

    @Test func zusammenfassung() {
        let cases: [(tool: String, arguments: String, expected: String)] = [
        ("bash", #"{"command":"make test\nmake run","timeout":60}"#, "make test ⏎ make run"),
        ("read", #"{"path":"App/PiApp.swift","offset":10}"#, "App/PiApp.swift"),
        ("edit", #"{"path":"a.swift","oldText":"x","newText":"y"}"#, "a.swift"),
        ("write", ##"{"path":"b.md","content":"# Titel\n"}"##, "b.md"),
        ("grep", #"{"pattern":"TODO"}"#, "TODO"),
        ("web_fetch", #"{"url":"https://example.com"}"#, "https://example.com"),
        ("todo", #"{"zeta":"z","alpha":"a","n":3}"#, "a"),
        ("todo", #"{"items":[{"text":"x"}],"n":3}"#, ""),
        ("bash", "{}", ""),
        ("bash", "", ""),
        ("bash", "nicht json\r\nzweite", "nicht json ⏎ zweite"),
        // Abgeschnittenes JSON: lieber nichts als ein Stück Rohtext.
        ("bash", #"{"command":"ma"#, ""),
        ("bash", " [1, 2", ""),
        ]
        for c in cases {
            #expect(Self.display(c.tool, c.arguments, nil) == .tool(summary: c.expected), "\(c.arguments)")
        }
    }

    /// Für beliebige JSON-Objekte: eine Zeile, nie ein JSON-Objekt, immer gleich.
    @Test func zusammenfassungIstEinzeiligUndStabil() throws {
        var random = SeededRandom(seed: 42)
        let keys = ["command", "path", "zeta", "alpha", "items", "n", "flag", "text"]
        let values: [Any] = ["eins", "zwei\nzeilen", "{\"verschachtelt\":1}", 3, true, ["a"], ["k": "v"], "\r\n"]
        for _ in 0..<500 {
            var obj: [String: Any] = [:]
            for _ in 0..<Int.random(in: 0...5, using: &random) {
                obj[keys.randomElement(using: &random)!] = values.randomElement(using: &random)!
            }
            let data = try JSONSerialization.data(withJSONObject: obj)
            let arguments = try #require(String(data: data, encoding: .utf8))
            let summary = ToolDisplay.summary(arguments: arguments)
            #expect(!summary.contains("\n") && !summary.contains("\r"), "\(arguments)")
            // Ein Text, der selbst wie JSON aussieht, darf durch; der ganze
            // Argument-String nie.
            #expect(summary != arguments || arguments == "{}" && summary.isEmpty, "\(arguments)")
            for _ in 0..<3 {
                #expect(ToolDisplay.summary(arguments: arguments) == summary)
            }
        }
    }
}

/// Dauern im Verlauf: lückenlose Stufen, keine Sekundenzahl über einer Minute
/// („3242s“ vom 09.12.).
@Suite struct DurationTextTests {
    @Test(arguments: [
        (UInt32(0), "0.0s"), (99, "0.0s"), (100, "0.1s"), (1234, "1.2s"), (9_999, "9.9s"),
        (10_000, "10s"), (42_000, "42s"), (59_999, "59s"), (60_000, "1m 0s"),
        (3_242_000, "54m 2s"), (3_599_999, "59m 59s"), (3_600_000, "1h 0m"),
        (3_780_000, "1h 3m"), (86_400_000, "24h 0m"), (UInt32.max, "1193h 2m"),
    ])
    func kurz(_ ms: UInt32, _ expected: String) {
        #expect(DurationText.short(ms: ms) == expected)
    }

    /// Für jede Dauer: höchstens eine Zahl über 59 (die führende), Sekunden
    /// nur unter einer Stunde, und die Stufen steigen monoton.
    @Test func formIstImmerKurz() {
        var random = SeededRandom(seed: 7)
        var samples: [UInt32] = (0..<2000).map { _ in UInt32.random(in: 0...UInt32.max, using: &random) }
        samples += (0..<2000).map { _ in UInt32.random(in: 0...7_200_000, using: &random) }
        for ms in samples {
            let text = DurationText.short(ms: ms)
            let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            #expect(numbers.dropFirst().allSatisfy { $0 < 60 }, "\(ms) → \(text)")
            if ms >= 60_000 { #expect(numbers.first.map { $0 < 60 || text.contains("h") } == true, "\(ms) → \(text)") }
            #expect(text.count <= 9, "\(ms) → \(text)")
        }
        let sorted = samples.sorted()
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            #expect(Self.seconds(DurationText.short(ms: a)) <= Self.seconds(DurationText.short(ms: b)), "\(a) / \(b)")
        }
    }

    /// Zurück in Sekunden, um die Reihenfolge zu prüfen.
    static func seconds(_ text: String) -> Double {
        var total = 0.0
        for part in text.split(separator: " ") {
            let unit = part.last!
            let value = Double(part.dropLast()) ?? 0
            total += value * (unit == "h" ? 3600 : unit == "m" ? 60 : 1)
        }
        return total
    }

    private static func tool(at seconds: Double, ms: UInt32?) -> ChatItem {
        ChatItem(id: UUID().uuidString, at: Date(timeIntervalSince1970: seconds),
                 content: .tool(name: "bash", arguments: "{}", progress: nil,
                                outcome: ms.map { ToolOutcome(text: "", isError: false, durationMs: $0) }))
    }

    private static func think(at seconds: Double) -> ChatItem {
        ChatItem(id: UUID().uuidString, at: Date(timeIntervalSince1970: seconds),
                 content: .assistant(blocks: [ContentBlock(kind: .thinking, text: "hm")], streaming: false,
                                     stop: nil, error: nil, model: nil, usage: nil))
    }

    @Test func gruppendauer() {
        #expect(DurationText.span(of: []) == nil)
        // Ein Aufruf: seine eigene Dauer.
        #expect(DurationText.span(of: [Self.tool(at: 100, ms: 1500)]) == 1500)
        // Vom ersten Beginn bis zum letzten Ende, Denkpausen inklusive.
        #expect(DurationText.span(of: [Self.tool(at: 100, ms: 1000), Self.think(at: 105),
                                       Self.tool(at: 110, ms: 2000)]) == 12_000)
        // Überlappend (parallel): das späteste Ende zählt, nicht das letzte.
        #expect(DurationText.span(of: [Self.tool(at: 100, ms: 30_000), Self.tool(at: 101, ms: 1000)]) == 30_000)
        // Unsortiert: der früheste Beginn zählt.
        #expect(DurationText.span(of: [Self.tool(at: 110, ms: 1000), Self.tool(at: 100, ms: 1000)]) == 11_000)
        // Ohne Dauer (läuft noch): bis zu seinem Beginn.
        #expect(DurationText.span(of: [Self.tool(at: 100, ms: 1000), Self.tool(at: 120, ms: nil)]) == 20_000)
        // Über das Limit hinaus: gekappt statt Absturz.
        #expect(DurationText.span(of: [Self.tool(at: 0, ms: 0), Self.tool(at: 1e9, ms: 0)]) == .max)
    }
}

/// Tool-Ausgabe im Verlauf: Argumente lesbar machen, lange Ausgaben kürzen,
/// die Kopfzeile einer Tool-Gruppe zählt.
@Suite struct ToolOutputTests {
    @Test func prettyJSONSortiertUndEinerueckt() {
        let pretty = ToolDisplay.prettyJSON("{\"b\":1,\"a\":[2,{\"d\":true}]}")
        #expect(pretty.contains("\n"))
        #expect(pretty.range(of: "\"a\"")!.lowerBound < pretty.range(of: "\"b\"")!.lowerBound)
    }

    @Test func kaputtesJSONBleibtWieEsIst() {
        #expect(ToolDisplay.prettyJSON("{kaputt") == "{kaputt")
    }

    @Test func kurzeAusgabeBleibtGanz() {
        #expect(ToolDisplay.clipLines("a\nb") == "a\nb")
    }

    @Test func langeAusgabeWirdGekuerzt() {
        let text = (1..<250).map { "Zeile \($0)" }.joined(separator: "\n")
        let clipped = ToolDisplay.clipLines(text)
        #expect(clipped.hasSuffix("\n… 49 weitere Zeilen"))
        #expect(clipped.split(separator: "\n").count == 201)
    }

    @Test func clipLinesGenaueGrenze() {
        // Genau maxLines Zeilen: unverändert (so wie der frühere Split
        // zählte: count > maxLines, nicht ≥).
        let genau = (1..<201).map { "Zeile \($0)" }.joined(separator: "\n")
        #expect(ToolDisplay.clipLines(genau) == genau)
        // Eine Zeile zu viel plus terminierender Zeilenwechsel: die letzte
        // Zeile ist leer, zählt aber wie der frühere Split mit
        // omittingEmptySubsequences: false.
        let mitTrenner = genau + "\n"
        #expect(ToolDisplay.clipLines(mitTrenner).hasSuffix("\n… 1 weitere Zeilen"))
    }

    private static func tool(_ outcome: ToolOutcome?) -> ChatItem {
        ChatItem(id: UUID().uuidString, content: .tool(name: "bash", arguments: "{}", progress: nil, outcome: outcome))
    }

    @Test func gruppenKopfzeileZaehlt() {
        let items = [Self.tool(nil),
                     Self.tool(ToolOutcome(text: "", isError: false, durationMs: 5)),
                     Self.tool(ToolOutcome(text: "", isError: true, durationMs: 5)),
                     Self.tool(ToolOutcome(text: "", isError: false, durationMs: 5, exitCode: 1)),
                     ChatItem(id: "x", content: .user(text: "hi", images: [], attachments: [], requestID: nil))]
        let summary = ToolGroupSummary(of: items)
        #expect(summary.toolCount == 4)
        #expect(summary.failedCount == 2)
        #expect(summary.working)
        #expect(!ToolGroupSummary(of: [Self.tool(ToolOutcome(text: "", isError: false, durationMs: 1))]).working)
        #expect(ToolGroupSummary(of: []).toolCount == 0)
    }
}
