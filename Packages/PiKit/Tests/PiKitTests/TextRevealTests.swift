import Foundation
import Testing
@testable import PiKit

@Suite struct TextRevealTests {
    let frame = 1.0 / 60

    @Test func showsInitialTextAtOnce() {
        var reveal = TextReveal(showing: "Hallo")
        #expect(reveal.isCaughtUp(with: "Hallo"))
        #expect(reveal.advance(in: "Hallo", by: frame, streaming: true) == "Hallo")
    }

    @Test func burstAppearsOverSeveralFrames() {
        var reveal = TextReveal(showing: "")
        let burst = String(repeating: "Wort ", count: 20) // 100 Zeichen auf einmal
        var lengths: [Int] = []
        while !reveal.isCaughtUp(with: burst) {
            lengths.append(reveal.advance(in: burst, by: frame, streaming: true).count)
        }
        // Weder auf einen Schlag noch zäh: in rund 0,1 bis 0,4 s.
        #expect(lengths.count > 6)
        #expect(Double(lengths.count) * frame < 0.4)
        // Jeder Frame zeigt mehr, keiner springt um mehr als ein Fünftel.
        #expect(zip(lengths, lengths.dropFirst()).allSatisfy { $1 > $0 })
        #expect(lengths.first! <= 20)
    }

    @Test func catchesUpFasterWhenMessageIsDone() {
        let text = String(repeating: "x", count: 200)
        func frames(streaming: Bool) -> Int {
            var reveal = TextReveal(showing: "")
            var n = 0
            while !reveal.isCaughtUp(with: text) { _ = reveal.advance(in: text, by: frame, streaming: streaming); n += 1 }
            return n
        }
        #expect(frames(streaming: false) < frames(streaming: true))
    }

    @Test func longPauseDoesNotJump() {
        var reveal = TextReveal(showing: "")
        let shown = reveal.advance(in: String(repeating: "a", count: 300), by: 5, streaming: true)
        #expect(shown.count < 150)
    }

    @Test func sameFrameTwiceDoesNotAdvance() {
        var reveal = TextReveal(showing: "ab")
        #expect(reveal.advance(in: "abcdef", by: 0, streaming: true) == "ab")
    }

    @Test func neverSplitsCharacters() {
        var reveal = TextReveal(showing: "")
        let text = "👩‍👩‍👧 Grüße 🇩🇪"
        var seen: [Substring] = []
        while !reveal.isCaughtUp(with: text) { seen.append(reveal.advance(in: text, by: frame / 4, streaming: true)) }
        #expect(seen.first == "👩‍👩‍👧")
        #expect(seen.last == text[...])
    }

    @Test func replacedTextFallsBackToCharacterBoundary() {
        var reveal = TextReveal(showing: "aé")       // é: 2 Bytes
        _ = reveal.advance(in: "a😀xyz", by: frame, streaming: true) // Position liegt mitten im Emoji
        #expect(reveal.shownUTF8 >= 1)
        let shown = reveal.advance(in: "a😀xyz", by: frame, streaming: true)
        #expect("a😀xyz".hasPrefix(shown))
    }

    @Test func shrinkingTextIsShownWhole() {
        var reveal = TextReveal(showing: "länger")
        #expect(reveal.advance(in: "kurz", by: frame, streaming: false) == "kurz")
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
}
