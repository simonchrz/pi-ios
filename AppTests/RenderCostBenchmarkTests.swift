import Foundation
import PiKit
import SwiftUI
import Testing
@testable import pi

/// Misst die zwei heißen Pfade beim Streaming: das Färben von Codeblöcken
/// und das Parsen von Diffs. Keine Zeit-Asserts — die Zahlen stehen im Log,
/// damit sich Änderungen vergleichen lassen.
@MainActor
@Suite(.timeLimit(.minutes(3)))
struct RenderCostBenchmarkTests {
    /// Ein realer Codeblock: ~200 Zeilen Swift mit Schlüsselwörtern,
    /// Strings, Kommentaren und Zahlen.
    static func swiftCode() -> String {
        let fn = """
        /// Kurzer Kommentar zu der Funktion.
        func prepare(name: String, count: Int) -> Data? {
            // Erst prüfen, dann bauen.
            guard count > 0, !name.isEmpty else { return nil }
            let greeting = "Hallo, \\(name)!"
            var total = 0
            for i in 0..<count { total += i * 42 }
            /* Ein Blockkommentar,
               der über zwei Zeilen geht. */
            return greeting.data(using: .utf8)
        }
        """
        return (0..<18).map { fn.replacingOccurrences(of: "prepare", with: "prepare\($0)") }
            .joined(separator: "\n\n")
    }

    /// Ein Diff mit ~550 Zeilen: Hunks mit Kontext, Hinzugefügtem und
    /// Entferntem.
    static func diffText() -> String {
        var out = ["--- a/App/Views/ChatItemView.swift", "+++ b/App/Views/ChatItemView.swift"]
        for h in 0..<10 {
            out.append("@@ -\(h * 50),50 +\(h * 50),52 @@ func section\(h)")
            for i in 0..<50 {
                out.append("     let value = compute(\(i)) // Kontextzeile \(i)")
                if i % 5 == 0 { out.append("-    alt.text = \"vorher \(i)\"") }
                if i % 3 == 0 { out.append("+    alt.text = \"nachher \(i)\"") }
            }
        }
        return out.joined(separator: "\n")
    }

    /// Färbt einen Codeblock, wie es `CodeBlock` tut: Regex plus Attribute.
    private static func highlighted(_ code: String, language: String = "swift") -> AttributedString {
        var attributed = AttributedString(code)
        for token in SyntaxHighlighter.tokens(in: code, language: language) {
            guard let range = Range(token.range, in: attributed) else { continue }
            switch token.kind {
            case .keyword: attributed[range].foregroundColor = .accentColor
            case .string: attributed[range].foregroundColor = .red
            case .comment: attributed[range].foregroundColor = .secondary
            case .number: attributed[range].foregroundColor = .purple
            }
        }
        return attributed
    }

    /// Der bisherige Pfad: beim Streaming wird pro Frame der ganze Block neu
    /// gefärbt (der Cache trifft nicht, der Text ist ja neu).
    @Test func farbeProFrame() {
        let code = Self.swiftCode()
        let frames = 30
        let start = CFAbsoluteTimeGetCurrent()
        for f in 0..<frames {
            _ = Self.highlighted(code + String(repeating: "x", count: f))
        }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(frames)
        print(String(format: "BENCHMARK färben: %.2f ms pro Frame (%d Zeilen, %d KB Code)",
                     ms, code.split(separator: "\n").count, code.utf8.count / 1024))
    }

    /// Der neue Pfad: der festgelegte Anfang ändert sich nur, wenn ein Stück
    /// festlegt; pro Frame ist es ein Cache-Treffer, pro Festlegung eine
    /// Regex über den neuen Anfang.
    @Test func farbeAusCache() {
        let code = Self.swiftCode()
        let cache = SmallCache<String, AttributedString>(capacity: 8)
        let key = "swift\u{0}" + code
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<30 {
            _ = cache.value(for: key) { Self.highlighted($0) }
        }
        let perFrame = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 30
        let missStart = CFAbsoluteTimeGetCurrent()
        _ = cache.value(for: key + "x") { Self.highlighted($0) }
        let miss = (CFAbsoluteTimeGetCurrent() - missStart) * 1000
        print(String(format: "BENCHMARK färben aus Cache: %.3f ms pro Frame, %.2f ms wenn ein Stück festlegt",
                     perFrame, miss))
    }

    /// Ein gesprächiger Build-Log: ~20k Zeilen, ANSI-Farben und am Ende
    /// Fortschrittsbalken mit \r, wie sie laufende Befehle ausgeben.
    static func chattyLog() -> String {
        var out = ""
        out.reserveCapacity(2_000_000)
        for i in 0..<20_000 {
            if i % 500 == 0 {
                out += "\u{1B}[32mCompiling module \(i / 500)…\u{1B}[0m"
            } else {
                out += "[\(i)] Bauzeile mit ein bisschen Text und der Zahl \(i).\n"
            }
            if i % 97 == 0 { out += "\r  [====    ] 42 %" }
        }
        return out
    }

    /// Laufende Tool-Aufrufe zeichnen bei jedem Fortschrittsschritt neu; pro
    /// Zeichnen laufen `clipLines` und `ToolOutputLine.last` über die ganze
    /// Ausgabe. Früher splitteten beide die komplette Ausgabe; jetzt scannt
    /// `clipLines` nur bis Zeile 200 und zählt den Rest über rohe UTF-8-
    /// Bytes, `ToolOutputLine.last` sucht rückwärts nur die letzte Zeile.
    @Test func laufendeToolAusgabe() {
        let log = Self.chattyLog()
        print("BENCHMARK log: \(log.utf8.count / 1024) KB, \(log.split(separator: "\n").count) Zeilen")
        let rounds = 10
        let clipStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<rounds { _ = ToolDisplay.clipLines(log) }
        let clip = (CFAbsoluteTimeGetCurrent() - clipStart) * 1000 / Double(rounds)
        let lastStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<rounds { _ = ToolOutputLine.last(in: log) }
        let last = (CFAbsoluteTimeGetCurrent() - lastStart) * 1000 / Double(rounds)
        print(String(format: "BENCHMARK laufende Ausgabe: %.2f ms clipLines, %.2f ms ToolOutputLine.last pro Zeichnen", clip, last))
    }

    /// Diffs: parsen pro Render (bisher) gegen Cache-Treffer (neu).
    @Test func diffZeilenParsen() {
        let diff = Self.diffText()
        let lines = DiffLines.lines(of: diff)
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<30 { _ = DiffLines.lines(of: diff) }
        let parse = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 30
        let cache = SmallCache<String, [DiffLines.Line]>(capacity: 8)
        let hitStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<30 { _ = cache.value(for: diff) { DiffLines.lines(of: $0) } }
        let hit = (CFAbsoluteTimeGetCurrent() - hitStart) * 1000 / 30
        print(String(format: "BENCHMARK diff: %.2f ms parsen pro Render, %.4f ms Cache-Treffer (%d Zeilen)",
                     parse, hit, lines.count))
    }
}