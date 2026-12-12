import Foundation

/// Wie der Verlauf einen Tool-Aufruf zeigt. Die Entscheidung liegt hier statt
/// in den Views, damit Tests sie ohne SwiftUI prüfen können: kein Fragebogen
/// als rohes JSON, offen nie doppelt (Verlauf und Antwortkarte), lesbare
/// Dauern.
public enum ToolDisplay: Equatable, Sendable {
    /// Fragebogen mit eigener Zeile.
    case questionnaire(QuestionnaireCall, QuestionnaireState)
    /// Gewöhnliche Tool-Zeile: Name und eine Zeile aus den Argumenten.
    case tool(summary: String)

    public init(name: String, arguments: String, outcome: ToolOutcome?) {
        if let call = QuestionnaireCall(tool: name, arguments: arguments) {
            self = .questionnaire(call, QuestionnaireState(call: call, outcome: outcome))
        } else {
            self = .tool(summary: Self.summary(arguments: arguments))
        }
    }

    /// Diese Schlüssel nennen, worum es beim Aufruf geht, in dieser Reihenfolge.
    static let summaryKeys = ["command", "path", "file_path", "pattern", "query", "url"]

    /// Das Wichtigste der Argumente in einer Zeile: Befehl oder Pfad, sonst
    /// der erste Text nach Schlüssel sortiert (stabil, nicht in der
    /// zufälligen Reihenfolge eines Dictionary). Nie mehrzeilig, nie die
    /// Argumente als JSON.
    public static func summary(arguments: String) -> String {
        guard let data = arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            // Kaputtes oder abgeschnittenes JSON zeigt nichts statt Rohtext.
            let start = arguments.drop { $0.isWhitespace }.first
            return start == "{" || start == "[" ? "" : oneLine(arguments)
        }
        for key in summaryKeys {
            if let v = obj[key] as? String { return oneLine(v) }
        }
        for key in obj.keys.sorted() {
            if let v = obj[key] as? String { return oneLine(v) }
        }
        return ""
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
    }

    /// Argumente als lesbares JSON (sortiert, eingerückt); was sich nicht
    /// parsen lässt, bleibt unverändert.
    public static func prettyJSON(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: out, encoding: .utf8)
        else { return json }
        return text
    }

    /// Lange Ausgaben kürzen, damit die Liste flüssig bleibt. Ein laufender
    /// Aufruf rendert bei jedem Fortschrittsschritt neu, deshalb kein
    /// ganzer Split (eine Substring-Allokation pro Zeile; gesprächige
    /// Ausgaben liegen im Megabyte-Bereich): Schnitt am maxLines-ten
    /// Zeilenende, Restzahl per utf8-Scan gezählt.
    public static func clipLines(_ text: String, maxLines: Int = 200) -> String {
        var search = text.startIndex
        var cut: String.Index?
        var found = 0
        for _ in 0..<maxLines {
            guard let newline = text.range(of: "\n", range: search..<text.endIndex) else { break }
            found += 1
            cut = newline.lowerBound
            search = newline.upperBound
        }
        guard found == maxLines, let cut else {
            // Weniger Zeilen als maxLines: alles wird gezeigt.
            guard maxLines == 0 else { return text }
            var newlines = 0
            var whole = text
            whole.withUTF8 { raw in
                var i = 0
                while i < raw.count {
                    if raw[i] == 0x0A { newlines += 1 }
                    i += 1
                }
            }
            return "\n… \(newlines + 1) weitere Zeilen"
        }
        var restNewlines = 0
        // UTF8View-Iteration validiert pro Byte und ist hier eine
        // Größenordnung zu langsam. Rohe UTF-8-Bytes zählen ist genauso
        // richtig, weil 0x0A ("\n") in UTF-8 nie ein Folge-Byte sein kann.
        var rest = text[cut...]
        rest.withUTF8 { raw in
            // Unchecked-Pointer: bounds-geprüfter Index kostet hier spürbar.
            guard let bytes = raw.baseAddress else { return }
            var i = 0
            while i < raw.count {
                if bytes[i] == 0x0A { restNewlines += 1 }
                i += 1
            }
        }
        // Das Zeilenende bei `cut` selbst beendet die letzte sichtbare
        // Zeile, der Rest zählt ab dort — so wie `split` die Zeilen zählt.
        return String(text[..<cut]) + "\n… \(restNewlines) weitere Zeilen"
    }
}

/// Die Kopfzeile einer Tool-Gruppe („12 Befehle ausgeführt, 2 fehlgeschlagen“).
public struct ToolGroupSummary: Equatable, Sendable {
    public let toolCount: Int
    public let failedCount: Int
    /// Läuft mindestens ein Aufruf noch (kein Ergebnis).
    public let working: Bool

    public init(of items: [ChatItem]) {
        var tools = 0
        var failed = 0
        var working = false
        for item in items {
            guard case .tool(_, _, _, let outcome) = item.content else { continue }
            tools += 1
            if let outcome {
                if outcome.isError || (outcome.exitCode ?? 0) != 0 { failed += 1 }
            } else {
                working = true
            }
        }
        toolCount = tools
        failedCount = failed
        self.working = working
    }
}

/// Zustand eines Fragebogens im Verlauf.
public enum QuestionnaireState: Equatable, Sendable {
    /// Noch offen: Beantwortet wird im Kasten über dem Eingabefeld, der
    /// Verlauf zeigt nur einen Hinweis (sonst stünden die Fragen doppelt da).
    case waiting
    /// Beantwortet, je Frage die Antwort oder nil.
    case answered([QuestionnaireCall.Answer?])
    case cancelled
    /// Das Tool meldet einen Fehler; der Text ist nie leer.
    case failed(String)
    /// Ergebnis in unbekanntem Format (etwa von ask_user_question): wie es ist.
    case unparsed(String)

    public init(call: QuestionnaireCall, outcome: ToolOutcome?) {
        guard let outcome else {
            self = .waiting
            return
        }
        if outcome.isError {
            let text = Self.withoutReceivedArguments(outcome.text)
            self = .failed(text.isEmpty ? "Fehlgeschlagen" : text)
        } else if QuestionnaireCall.isCancelled(outcome.text) {
            self = .cancelled
        } else {
            let answers = call.answers(in: outcome.text)
            self = answers.contains { $0 != nil } ? .answered(answers) : .unparsed(outcome.text)
        }
    }

    /// Ob der Verlauf die Fragen samt Optionen zeigt. Offen nicht: Die
    /// stehen dann in der Antwortkarte. Fehlgeschlagen auch nicht: Der
    /// Fragebogen kam nie zur Antwort, meist ist es ein ungültiger Aufruf,
    /// den das Modell gleich korrigiert wiederholt; mit Optionen stünde er
    /// doppelt da (Fehler vom 11.12.).
    public var showsQuestions: Bool {
        switch self {
        case .waiting, .failed: false
        case .answered, .cancelled, .unparsed: true
        }
    }

    /// pis Validierungsfehler hängt die kompletten Argumente als JSON an
    /// („Received arguments: …“); im Verlauf reicht die Liste der Fehler.
    static func withoutReceivedArguments(_ text: String) -> String {
        let cut = text.range(of: "Received arguments:").map { String(text[..<$0.lowerBound]) } ?? text
        return cut.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Die Antworten je Frage, soweit bekannt.
    public var answers: [QuestionnaireCall.Answer?] {
        if case .answered(let answers) = self { answers } else { [] }
    }
}

/// Dauern im Verlauf.
public enum DurationText {
    /// Kurz: „1.2s“, „42s“, „54m 2s“, „1h 3m“. Abgeschnitten, nicht
    /// gerundet, damit die Stufen lückenlos sind (9 999 ms ist „9.9s“, nicht
    /// „10.0s“) und unabhängig vom Gebietsschema.
    public static func short(ms: UInt32) -> String {
        if ms < 10_000 {
            let tenths = ms / 100
            return "\(tenths / 10).\(tenths % 10)s"
        }
        let s = ms / 1000
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// Die Dauer einer Tool-Gruppe in ms: vom frühesten Beginn bis zum
    /// spätesten Ende eines Eintrags (Ende eines Tools: Beginn plus seine
    /// Dauer), also die Phase samt Denkpausen. nil ohne Einträge.
    public static func span(of items: [ChatItem]) -> UInt32? {
        var start: Date?
        var finish: Date?
        for item in items {
            var end = item.at
            if case .tool(_, _, _, let outcome) = item.content, let ms = outcome?.durationMs {
                end = item.at.addingTimeInterval(Double(ms) / 1000)
            }
            start = min(start ?? item.at, item.at)
            finish = max(finish ?? end, end)
        }
        guard let start, let finish else { return nil }
        let ms = (finish.timeIntervalSince(start) * 1000).rounded()
        guard ms.isFinite else { return nil }
        return ms >= Double(UInt32.max) ? .max : UInt32(max(0, ms))
    }
}
