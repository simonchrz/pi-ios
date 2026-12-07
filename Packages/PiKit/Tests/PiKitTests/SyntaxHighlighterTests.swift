import Foundation
import Testing

@testable import PiKit

struct SyntaxHighlighterTests {
    @Test func findsKeywordsStringsNumbersAndComments() {
        let code = #"""
            // Ein Kommentar
            let text = "hallo \"welt\""
            let zahl = 42
            """#
        let tokens = SyntaxHighlighter.tokens(in: code, language: "swift")
        let kinds = tokens.map(\.kind)
        #expect(kinds.contains(.comment))
        #expect(kinds.contains(.keyword)) // let
        #expect(kinds.contains(.string))
        #expect(kinds.contains(.number))
        // Der String darf keine Schlüsselwörter aus dem Inneren enthalten.
        let stringTokens = tokens.filter { $0.kind == .string }
        #expect(stringTokens.count == 1)
    }

    @Test func commentsWinOverStringsAndKeywords() {
        let code = #"let s = "// kein Kommentar, aber einer""#
        let tokens = SyntaxHighlighter.tokens(in: code, language: "swift")
        // Erst das Schlüsselwort let, dann der String; im String steht "//"
        // und darf nicht noch einmal als Kommentar auftauchen.
        #expect(tokens.first?.kind == .keyword)
        #expect(tokens.contains { $0.kind == .string })
        #expect(!tokens.contains { $0.kind == .comment })
    }

    @Test func unknownLanguageStillGetsStringsAndNumbers() {
        let code = #"x = "hi" 7"#
        let tokens = SyntaxHighlighter.tokens(in: code, language: "brainfuck")
        #expect(tokens.map(\.kind) == [.string, .number])
    }

    @Test func jsonTrueIsNullAKeywordButNotInsideStrings() {
        let tokens = SyntaxHighlighter.tokens(in: #"{"a": true, "b": "true"}"#, language: "json")
        let keywords = tokens.filter { $0.kind == .keyword }
        #expect(keywords.count == 1)
    }
}