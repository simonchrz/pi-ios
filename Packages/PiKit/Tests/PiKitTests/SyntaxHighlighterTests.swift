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

    private func comments(_ code: String, _ language: String) -> [String] {
        SyntaxHighlighter.tokens(in: code, language: language)
            .filter { $0.kind == .comment }
            .map { String(code[$0.range]) }
    }

    @Test func commentSyntaxDependsOnTheLanguage() {
        // Swift: # ist eine Compiler-Direktive, kein Kommentar.
        #expect(comments("#if DEBUG\nlet a = 1 // eins\n#endif", "swift") == ["// eins"])
        // JavaScript: i-- ist kein Kommentar.
        #expect(comments("i--; // runter", "js") == ["// runter"])
        // Python: // ist Ganzzahldivision, # der Kommentar.
        #expect(comments("x = 7 // 2  # halbe", "py") == ["# halbe"])
        // SQL: -- ist der Kommentar.
        #expect(comments("SELECT 1 -- eins", "sql") == ["-- eins"])
        // Unbekannt: alles Gängige.
        #expect(comments("a # b", "brainfuck") == ["# b"])
    }

    @Test func stringsEndAtTheLineEnd() {
        // Ein Apostroph (oder eine Rust-Lifetime) färbt nicht den Rest des Blocks.
        let code = "let a: &'x str;\nlet b: &'y str;"
        let tokens = SyntaxHighlighter.tokens(in: code, language: "rust")
        #expect(tokens.filter { $0.kind == .keyword && code[$0.range] == "let" }.count == 2)
        #expect(!tokens.contains { $0.kind == .string })
    }

    @Test func aliasesMapToTheirFamily() {
        #expect(SyntaxHighlighter.family("PY") == "python")
        #expect(SyntaxHighlighter.family("zsh") == "bash")
        #expect(SyntaxHighlighter.family("swift") == "swift")
        #expect(SyntaxHighlighter.tokens(in: "def f(): pass", language: "py").first?.kind == .keyword)
    }

    @Test func expressionIsBuiltOncePerFamily() {
        let a = SyntaxHighlighter.expression(for: "swift")
        let b = SyntaxHighlighter.expression(for: "swift")
        #expect(a != nil)
        #expect(a === b)
    }
}
