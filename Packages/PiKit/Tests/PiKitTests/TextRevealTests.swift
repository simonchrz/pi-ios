import Foundation
import Testing
@testable import PiKit

@Suite struct TextRevealTests {
    /// Spielt einen Stream durch: zu den Zeiten in `chunks` kommt Text dazu,
    /// dazwischen läuft die Ansicht mit 60 Bildern pro Sekunde. Gibt die
    /// aufgedeckten Stücke zurück.
    func reveal(_ chunks: [(at: TimeInterval, text: String)], until end: TimeInterval, finishAt: TimeInterval? = nil) -> [String] {
        var reveal = TextReveal(showing: "")
        var received = ""
        var pieces: [String] = []
        var shown = 0
        var now = 0.0
        var next = chunks.startIndex
        while now <= end {
            while next < chunks.endIndex, chunks[next].at <= now {
                received += chunks[next].text
                next += 1
            }
            let streaming = finishAt.map { now < $0 } ?? true
            let visible = reveal.advance(in: received, at: now, streaming: streaming)
            if visible.utf8.count > shown {
                pieces.append(String(visible.utf8.dropFirst(shown))!)
                shown = visible.utf8.count
            }
            now += 1.0 / 60
        }
        return pieces
    }

    /// Wortweise wie pi es schickt: alle 50 ms ein Token.
    func tokens(_ text: String, every interval: TimeInterval = 0.05) -> [(at: TimeInterval, text: String)] {
        var out: [(TimeInterval, String)] = []
        var word = ""
        for c in text {
            word.append(c)
            if c == " " { out.append((Double(out.count) * interval, word)); word = "" }
        }
        if !word.isEmpty { out.append((Double(out.count) * interval, word)) }
        return out
    }

    @Test func showsInitialTextAtOnce() {
        var reveal = TextReveal(showing: "Hallo")
        #expect(reveal.isSettled(with: "Hallo", at: 0))
        #expect(reveal.advance(in: "Hallo", at: 0, streaming: true) == "Hallo")
    }

    @Test func revealsSentenceBySentence() {
        let text = "Das ist der erste Satz. Hier kommt der zweite! Und ein dritter? Ja."
        let pieces = reveal(tokens(text), until: 2, finishAt: 1.5)
        #expect(pieces == ["Das ist der erste Satz. ", "Hier kommt der zweite! ", "Und ein dritter? ", "Ja."])
    }

    @Test func abbreviationsAndNumbersDoNotEndSentences() {
        let text = "Nimm z.B. Version 3.5 und am 3. Dezember bzw. später das Update. Fertig "
        let pieces = reveal([(0, text)], until: 1)
        #expect(pieces.first == "Nimm z.B. Version 3.5 und am 3. Dezember bzw. später das Update. ")
    }

    @Test func longSentenceIsRevealedAtWordBoundaryAfterTimeout() {
        // Ein Satz ohne Ende, ein Wort alle 50 ms.
        let words = tokens(String(repeating: "lang ", count: 40))
        let pieces = reveal(words, until: 1.0)
        #expect(pieces.count >= 2)
        // Erstes Stück erst nach dem Warten, und nie mitten im Wort.
        #expect(pieces.allSatisfy { $0.hasSuffix(" ") })
        #expect(pieces.first!.split(separator: " ").count >= Int(TextReveal.maxHold / 0.05))
    }

    @Test func unfinishedWordIsHeldBack() {
        var reveal = TextReveal(showing: "")
        _ = reveal.advance(in: "Donaudampfschifff", at: 0, streaming: true)
        #expect(reveal.advance(in: "Donaudampfschifff", at: 1, streaming: true) == "")
    }

    @Test func restAppearsWhenMessageIsDone() {
        var reveal = TextReveal(showing: "")
        _ = reveal.advance(in: "Erster Satz. Rest ohne Ende", at: 0, streaming: true)
        #expect(reveal.advance(in: "Erster Satz. Rest ohne Ende", at: 0.01, streaming: false) == "Erster Satz. Rest ohne Ende")
    }

    @Test func linesAndCodeAreRevealedLineByLine() {
        let text = "- eins\n- zwei\n\n```swift\nlet a = 1\nlet b = 2\n```\n"
        let pieces = reveal([(0, text)], until: 2)
        #expect(pieces == ["- eins\n", "- zwei\n\n", "```swift\n", "let a = 1\n", "let b = 2\n", "```\n"])
    }

    @Test func newPieceFadesInAndNextWaitsForIt() {
        var reveal = TextReveal(showing: "")
        let text = "Eins. Zwei. "
        #expect(reveal.advance(in: text, at: 0, streaming: true) == "Eins. ")
        #expect(reveal.freshUTF8 == 0)
        #expect(reveal.fadeProgress(at: TextReveal.fadeDuration / 2) == 0.5)
        #expect(reveal.advance(in: text, at: TextReveal.fadeDuration / 2, streaming: true) == "Eins. ")
        #expect(reveal.advance(in: text, at: TextReveal.fadeDuration, streaming: true) == text)
        #expect(reveal.freshUTF8 == "Eins. ".utf8.count)
        #expect(!reveal.isSettled(with: text, at: TextReveal.fadeDuration))
        #expect(reveal.isSettled(with: text, at: 2 * TextReveal.fadeDuration))
    }

    @Test func umlautsAndEmojiStayWhole() {
        let text = "Grüße aus Köln 👩‍👩‍👧 und 🇩🇪 sowieso "
        let pieces = reveal(tokens(text), until: 2)
        #expect(pieces.joined() == text)
        #expect(pieces.allSatisfy { $0.hasSuffix(" ") })
    }

    @Test func replacedTextFallsBackToCharacterBoundary() {
        var reveal = TextReveal(showing: "aé")                  // é: 2 Bytes
        let shown = reveal.advance(in: "a😀 xyz", at: 0, streaming: true) // Position mitten im Emoji
        #expect("a😀 xyz".hasPrefix(shown))
        #expect(reveal.advance(in: "a😀 xyz", at: 1, streaming: false) == "a😀 xyz")
    }

    @Test func shrinkingTextIsShownWhole() {
        var reveal = TextReveal(showing: "länger")
        #expect(reveal.advance(in: "kurz", at: 0, streaming: true) == "kurz")
    }
}

@Suite struct MarkdownBlockTests {
    @Test func splitsParagraphsHeadingsAndCode() {
        let blocks = MarkdownBlock.parse("# Titel\n\nErster **Absatz**\nzweite Zeile\n\n```swift\nlet x = 1\n```\nDanach")
        #expect(blocks == [
            .heading(level: 1, text: "Titel"),
            .paragraph("Erster **Absatz**\nzweite Zeile"),
            .code(language: "swift", code: "let x = 1"),
            .paragraph("Danach"),
        ])
    }

    @Test func openCodeBlockWhileStreaming() {
        #expect(MarkdownBlock.parse("Text\n```py\nprint(1)") == [.paragraph("Text"), .code(language: "py", code: "print(1)")])
    }

    @Test func parsesTables() {
        let text = """
        Vorher.

        | Variante | Aufwand |
        |---|---|
        | A | klein |
        | B | groß |

        Danach.
        """
        #expect(MarkdownBlock.parse(text) == [
            .paragraph("Vorher."),
            .table(header: ["Variante", "Aufwand"], rows: [["A", "klein"], ["B", "groß"]]),
            .paragraph("Danach."),
        ])
    }

    @Test func pipesInTextStayParagraph() {
        let blocks = MarkdownBlock.parse("Entweder A | B oder C\nund weiter")
        #expect(blocks == [.paragraph("Entweder A | B oder C\nund weiter")])
    }

    @Test func halfWrittenTableStaysParagraph() {
        // Beim Streaming steht erst die Kopfzeile da: kein Trenner, also
        // bleibt es Absatz, bis die Trennzeile ankommt.
        let blocks = MarkdownBlock.parse("| Variante | Aufwand |")
        #expect(blocks == [.paragraph("| Variante | Aufwand |")])
    }

    @Test func tableRightAfterTextKeepsOrder() {
        // Modelle schreiben den Einleitungssatz oft ohne Leerzeile davor.
        let text = "Hier die Übersicht:\n| A | B |\n|---|---|\n| 1 | 2 |\nDanach."
        #expect(MarkdownBlock.parse(text) == [
            .paragraph("Hier die Übersicht:"),
            .table(header: ["A", "B"], rows: [["1", "2"]]),
            .paragraph("Danach."),
        ])
    }

    @Test func textLineWithPipeBeforeTableStaysParagraph() {
        let text = "Entweder A | B:\n| A | B |\n|---|---|\n| 1 | 2 |"
        #expect(MarkdownBlock.parse(text) == [
            .paragraph("Entweder A | B:"),
            .table(header: ["A", "B"], rows: [["1", "2"]]),
        ])
    }

    @Test func tableRowsFollowHeaderColumnCount() {
        let text = "| A | B |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |"
        #expect(MarkdownBlock.parse(text) == [
            .table(header: ["A", "B"], rows: [["1", ""], ["1", "2"]]),
        ])
    }

    @Test func pipesInCodeOrEscapedDoNotSplitCells() {
        let text = "| Befehl | Zweck |\n|---|---|\n| `ls | grep x` | filtern |\n| a \\| b | oder |"
        #expect(MarkdownBlock.parse(text) == [
            .table(header: ["Befehl", "Zweck"], rows: [["`ls | grep x`", "filtern"], ["a | b", "oder"]]),
        ])
    }

    @Test func unclosedBacktickInCellSplitsAllPipes() {
        let text = "| A | B |\n|---|---|\n| `ls | grep"
        #expect(MarkdownBlock.parse(text) == [
            .table(header: ["A", "B"], rows: [["`ls", "grep"]]),
        ])
    }

    @Test func growingTextOnlyChangesLastBlock() {
        let full = "## A\n\nEins zwei.\n\nDrei vier fünf sechs."
        var previous = MarkdownBlock.parse("")
        for end in full.indices.dropFirst() {
            let blocks = MarkdownBlock.parse(String(full[..<end]))
            let stable = previous.dropLast()
            #expect(Array(blocks.prefix(stable.count)) == Array(stable))
            previous = blocks
        }
    }

    @Test func hashWithoutSpaceIsNoHeading() {
        #expect(MarkdownBlock.parse("#hashtag") == [.paragraph("#hashtag")])
    }

    static let samples = [
        "## A\n\nEins zwei.\n\nDrei vier fünf sechs.",
        "# Titel\n\nErster **Absatz**\nzweite Zeile\n\n```swift\nlet x = 1\n\nlet y = 2\n```\nDanach\n\n### Ende",
        "Text\n```py\nprint(1)\n# kein Titel\n```\n\n- a\n- b\n\n```\noffen",
        "Ümläute 🚀\n\n\n\n#Kein Titel\n# Titel\nAbsatz\r\nmit CRLF\n\nEnde",
        "Übersicht:\n| A | `x | y` |\n|---|:-:|\n| 1 | 2 |\nDanach\n\n| C |\n|-|\n| 3 |",
    ]

    @Test func incrementalParserMatchesFullParseWhileGrowing() {
        for full in Self.samples {
            let parser = MarkdownParser()
            var end = full.startIndex
            while end < full.endIndex {
                end = full.index(after: end)
                let text = String(full[..<end])
                #expect(parser.blocks(for: text) == MarkdownBlock.parse(text), "bei \(text.debugDescription)")
            }
        }
    }

    @Test func incrementalParserStartsOverWhenTheBeginningChanges() {
        let parser = MarkdownParser()
        _ = parser.blocks(for: "# Alt\n\nEins\n\nZwei")
        let replaced = "# Neu\n\nEins\n\nZwei"
        #expect(parser.blocks(for: replaced) == MarkdownBlock.parse(replaced))
        let shorter = "# Neu"
        #expect(parser.blocks(for: shorter) == MarkdownBlock.parse(shorter))
        #expect(parser.blocks(for: shorter) == MarkdownBlock.parse(shorter))
    }
}

@Suite struct SmallCacheTests {
    @Test func keepsTheLastValuesAndDropsTheOldest() {
        let cache = SmallCache<String, Int>(capacity: 2)
        var calls = 0
        func get(_ k: String) -> Int { cache.value(for: k) { calls += 1; return $0.count } }
        #expect(get("a") == 1)
        #expect(get("bb") == 2)
        #expect(get("a") == 1)
        #expect(calls == 2)
        // "bb" ist jetzt der älteste und fällt für "ccc" raus.
        #expect(get("ccc") == 3)
        #expect(get("a") == 1)
        #expect(calls == 3)
        #expect(get("bb") == 2)
        #expect(calls == 4)
    }
}
