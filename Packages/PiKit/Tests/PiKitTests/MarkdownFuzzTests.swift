import Foundation
import Testing
@testable import PiKit

/// Der Markdown-Parser mit zufällig zusammengesetzten Texten aus den
/// Bausteinen, an denen er schon gescheitert ist (Tabellen, Striche in Code,
/// offene Codeblöcke, CRLF, Emoji). Der Seed steht in jeder Meldung.
@Suite struct MarkdownFuzzTests {
    static let pieces: [(String, Int)] = [
        ("wort", 12), (" ", 8), ("\n", 10), ("\n\n", 4), ("\r\n", 2), ("\r", 1), ("\t", 1),
        ("|", 8), (" | ", 6), ("|---|---|", 3), (":--", 1), ("-", 3), ("\\|", 2), ("\\", 1),
        ("`", 4), ("```", 3), ("```swift", 2), ("````", 1), ("#", 3), ("## ", 2), ("####### ", 1),
        ("**", 2), ("*", 1), ("_", 1), ("[a](https://x.y)", 1), ("> ", 1), ("1. ", 1),
        ("ä", 2), ("ß", 1), ("🧪", 2), ("👩‍💻", 1), ("日本", 1), ("é", 1),
        (String(repeating: "lang", count: 60), 1),
    ]

    /// Einer der ersten 1000 Fälle eines Seeds; `n` Bausteine.
    static func text(seed: UInt64) -> String {
        var random = SeededRandom(seed: seed)
        let count = Int.random(in: 0...60, using: &random)
        return (0..<count).map { _ in random.weighted(pieces) }.joined()
    }

    /// Die Zeichen, die als Inhalt zählen: ohne Leerraum und ohne die
    /// Syntax, die der Parser bewusst entfernt.
    static func content(_ text: String) -> [Character: Int] {
        var counts: [Character: Int] = [:]
        for ch in text where !ch.isWhitespace && !"#|-:\\`".contains(ch) {
            counts[ch, default: 0] += 1
        }
        return counts
    }

    static func content(_ blocks: [MarkdownBlock]) -> [Character: Int] {
        content(blocks.map { block in
            switch block {
            case .paragraph(let text): text
            case .heading(_, let text): text
            case .code(let language, let code): language + " " + code
            case .table(let header, let rows): (header + rows.flatMap { $0 }).joined(separator: " ")
            }
        }.joined(separator: " "))
    }

    static func isSubset(_ a: [Character: Int], of b: [Character: Int]) -> Bool {
        a.allSatisfy { ch, n in b[ch, default: 0] >= n }
    }

    @Test(arguments: 0..<10)
    func regelnGeltenFürErzeugteTexte(batch: Int) {
        for n in 0..<1000 {
            let seed = UInt64(batch * 1000 + n)
            let text = Self.text(seed: seed)
            let blocks = MarkdownBlock.parse(text)
            let context = Comment(rawValue: "seed \(seed): \(text.debugDescription)")

            // Kein Inhalt kommt dazu oder doppelt vor.
            let found = Self.content(blocks)
            let given = Self.content(text)
            #expect(Self.isSubset(found, of: given), context)
            // Ohne Tabellen geht auch nichts verloren (in Tabellen fallen
            // überzählige Zellen bewusst weg).
            if !text.contains("|") { #expect(found == given, context) }

            for block in blocks {
                switch block {
                case .paragraph(let text):
                    #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, context)
                case .heading(let level, _):
                    #expect((1...6).contains(level), context)
                case .table(let header, let rows):
                    #expect(!header.isEmpty || rows.allSatisfy { $0.isEmpty }, context)
                    #expect(rows.allSatisfy { $0.count == header.count }, context)
                case .code:
                    break
                }
            }
            // Zeilenenden: CRLF und CR lesen sich wie LF.
            let unix = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            #expect(MarkdownBlock.parse(unix) == blocks, context)
        }
    }

    /// Beim Streaming wächst der Text um Stücke beliebiger Länge (auch
    /// mitten in Emoji-Folgen); der inkrementelle Parser liefert dabei immer
    /// dasselbe wie das Lesen von vorn.
    @Test(arguments: 0..<4)
    func inkrementellGleichVollständig(batch: Int) {
        for n in 0..<100 {
            let seed = UInt64(50_000 + batch * 100 + n)
            var random = SeededRandom(seed: seed)
            let text = Self.text(seed: seed)
            let parser = MarkdownParser()
            var end = text.startIndex
            while end < text.endIndex {
                end = text.index(end, offsetBy: Int.random(in: 1...8, using: &random), limitedBy: text.endIndex)
                    ?? text.endIndex
                let prefix = String(text[..<end])
                #expect(parser.blocks(for: prefix) == MarkdownBlock.parse(prefix), "seed \(seed) bei \(prefix.debugDescription)")
            }
            // Ab und zu ändert sich der Anfang (neue Nachricht im selben View).
            let other = Self.text(seed: seed &+ 1)
            #expect(parser.blocks(for: other) == MarkdownBlock.parse(other), "seed \(seed)")
        }
    }

    // MARK: Gefunden beim Fuzzing

    @Test func crlfTrenntZeilen() {
        #expect(MarkdownBlock.parse("# Titel\r\n\r\nText\r\n```\r\ncode\r\n```")
            == [.heading(level: 1, text: "Titel"), .paragraph("Text"), .code(language: "", code: "code")])
    }

    @Test func zaunMitSpracheBeendetKeinenCodeblock() {
        // Vorher endete der Block bei „```swift“, und „swift“ fehlte.
        #expect(MarkdownBlock.parse("```\na\n```swift\nb\n```")
            == [.code(language: "", code: "a\n```swift\nb")])
    }

    @Test func vierBackticksUmschliessenDrei() {
        let text = "````markdown\n```bash\nmake\n```\n````\nDanach"
        #expect(MarkdownBlock.parse(text)
            == [.code(language: "markdown", code: "```bash\nmake\n```"), .paragraph("Danach")])
    }
}
