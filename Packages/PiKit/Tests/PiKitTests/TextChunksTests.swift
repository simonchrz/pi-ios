@testable import PiKit
import Testing

@Suite struct TextChunksTests {
    /// Prüft die Stücke: in Reihenfolge, lückenlos bis auf je einen
    /// Zeilenumbruch, und keins über den Grenzen.
    private func check(_ text: String, max: Int = TextChunks.maxCharacters, lines: Int = TextChunks.maxLines) -> [String] {
        let chars = Array(text)
        let ranges = TextChunks.ranges(in: text, maxCharacters: max, maxLines: lines)
        var pos = 0
        var rebuilt = ""
        for (k, r) in ranges.enumerated() {
            let gap = String(chars[pos..<r.lowerBound])
            #expect(gap.isEmpty || (gap == "\n" && k > 0))
            rebuilt += gap + String(chars[r])
            #expect(r.count <= max)
            #expect(chars[r].filter { $0 == "\n" }.count < lines)
            pos = r.upperBound
        }
        #expect(pos == chars.count)
        #expect(rebuilt == text)
        return ranges.map { String(chars[$0]) }
    }

    @Test func kurzerTextBleibtGanz() {
        #expect(TextChunks.ranges(in: "") == [0..<0])
        #expect(TextChunks.ranges(in: "Hallo\n\nWelt") == [0..<11])
    }

    /// Der Gedanke von 08:49: 26 495 Zeichen, 383 Zeilen, viele Leerzeilen.
    @Test func langerGedanke() {
        let para = String(repeating: "Ein Satz im Gedanken mit etwas Inhalt. ", count: 8)
        let text = (0..<190).map { "Absatz \($0): " + para }.joined(separator: "\n\n")
        #expect(text.count > 26_000)
        let pieces = check(text)
        #expect(pieces.count > 10)
        // Geteilt an Absätzen: Kein Stück beginnt mitten im Satz.
        #expect(pieces.allSatisfy { $0.isEmpty || $0.hasPrefix("Absatz") })
    }

    /// 200 Zeilen Tool-Ausgabe, kurz, aber zu viele Zeilen für ein Stück.
    @Test func vieleKurzeZeilen() {
        let text = (0..<200).map { "zeile \($0)" }.joined(separator: "\n")
        let pieces = check(text)
        #expect(pieces.count == 4)
        #expect(pieces[0].hasPrefix("zeile 0\n") && pieces[1].hasPrefix("zeile 60\n"))
    }

    /// Eine einzige lange Zeile: nach Leerzeichen geteilt, ohne hart.
    @Test func langeZeile() {
        let words = String(repeating: "wort ", count: 1000)
        for piece in check(words, max: 100) {
            #expect(piece.isEmpty || piece.hasPrefix("wort"))
        }
        let blob = String(repeating: "x", count: 250)
        #expect(check(blob, max: 100) == [String(repeating: "x", count: 100), String(repeating: "x", count: 100), String(repeating: "x", count: 50)])
    }
}
