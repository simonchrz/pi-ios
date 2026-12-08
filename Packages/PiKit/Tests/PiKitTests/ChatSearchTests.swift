import Foundation
import Testing
@testable import PiKit

@Suite struct ChatSearchTests {
    private func item(_ id: String, _ content: ChatItem.Content) -> ChatItem {
        ChatItem(id: id, content: content)
    }

    @Test func findetTrefferOhneRücksichtAufDieSchreibweise() {
        let items = [
            item("a", .user(text: "Hallo Welt", images: [], attachments: [], requestID: nil)),
            item("b", .user(text: "irgendwas anderes", images: [], attachments: [], requestID: nil)),
        ]
        let hits = ChatSearch.hits(query: "HALLO", in: items)
        #expect(hits.map(\.itemID) == ["a"])
    }

    @Test func akzenteSindEgal() {
        let items = [item("a", .user(text: "Übersicht der Änderungen", images: [], attachments: [], requestID: nil))]
        #expect(ChatSearch.hits(query: "ubersicht", in: items).map(\.itemID) == ["a"])
        #expect(ChatSearch.hits(query: "änder", in: items).map(\.itemID) == ["a"])
    }

    @Test func knapperUmDenTrefferMitAuslassungen() {
        let lang = String(repeating: "x", count: 100)
        let items = [item("a", .assistant(blocks: [ContentBlock(kind: .text, text: lang + "TREFFER" + lang)], streaming: false, stop: nil, error: nil, model: nil, usage: nil))]
        let hit = ChatSearch.hits(query: "treffer", in: items).first
        #expect(hit?.snippet.hasPrefix("…") == true)
        #expect(hit?.snippet.hasSuffix("…") == true)
        #expect(hit?.snippet.contains("TREFFER") == true)
    }

    @Test func leererQueryFindetNichts() {
        let items = [item("a", .user(text: "Hallo", images: [], attachments: [], requestID: nil))]
        #expect(ChatSearch.hits(query: "   ", in: items).isEmpty)
        #expect(ChatSearch.hits(query: "", in: items).isEmpty)
    }

    @Test func suchtInToolNameArgumentenUndErgebnis() {
        let outcome = ToolOutcome(text: "Datei geschrieben", isError: false, durationMs: nil, exitCode: 0, diff: "", images: [])
        let items = [item("a", .tool(name: "bash", arguments: "ls ~/src", progress: nil, outcome: outcome))]
        #expect(ChatSearch.hits(query: "src", in: items).map(\.itemID) == ["a"])
        #expect(ChatSearch.hits(query: "geschrieben", in: items).map(\.itemID) == ["a"])
        #expect(ChatSearch.hits(query: "bash", in: items).map(\.itemID) == ["a"])
    }

    @Test func zeilenumbrücheImKnapperWerdenZuLeerzeichen() {
        let items = [item("a", .user(text: "erst\nzweite Zeile mit TREFFER hier", images: [], attachments: [], requestID: nil))]
        let snippet = ChatSearch.hits(query: "treffer", in: items).first?.snippet ?? ""
        #expect(!snippet.contains("\n"))
        #expect(snippet.contains("zweite Zeile"))
    }
}
@Suite struct AnswerTextTests {
    @Test func ohneGedankenUndLeereBlöcke() {
        let blocks = [
            ContentBlock(kind: .thinking, text: "hm"),
            ContentBlock(kind: .text, text: "  Erster Teil.\n"),
            ContentBlock(kind: .text, text: "   "),
            ContentBlock(kind: .text, text: "```swift\nlet x = 1\n```"),
        ]
        #expect(blocks.answerText == "Erster Teil.\n\n```swift\nlet x = 1\n```")
    }
}
