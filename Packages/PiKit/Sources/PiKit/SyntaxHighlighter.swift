import Foundation

/// Färbbare Token im Code eines Markdown-Codeblocks, für die Anzeige.
/// Die Zuordnung der Token zu Farben bleibt bei der App; hier geht es nur
/// darum, welches Stück Code was ist.
public enum SyntaxHighlighter {
    public enum TokenKind: Equatable, Sendable {
        case keyword
        case string
        case comment
        case number
    }

    public struct Token: Equatable, Sendable {
        public var range: Range<String.Index>
        public var kind: TokenKind
    }

    /// Die Schlüsselwörter je Sprachfamilie; unbekannte Sprachen bekommen
    /// keine Schlüsselwörter, aber Strings, Kommentare und Zahlen.
    static let keywords: [String: Set<String>] = [
        "swift": ["func", "let", "var", "if", "else", "guard", "for", "while", "return",
                  "struct", "class", "enum", "protocol", "extension", "import", "public",
                  "private", "internal", "static", "async", "await", "throws", "try",
                  "catch", "switch", "case", "default", "true", "false", "nil", "self",
                  "some", "any", "init", "deinit", "in", "break", "continue", "typealias"],
        "python": ["def", "class", "import", "from", "return", "if", "elif", "else", "for",
                   "while", "in", "not", "and", "or", "is", "None", "True", "False",
                   "with", "as", "try", "except", "finally", "raise", "yield", "lambda",
                   "pass", "break", "continue", "global", "nonlocal", "async", "await"],
        "javascript": ["function", "const", "let", "var", "if", "else", "for", "while",
                       "return", "class", "extends", "new", "import", "from", "export",
                       "default", "async", "await", "try", "catch", "finally", "throw",
                       "typeof", "instanceof", "true", "false", "null", "undefined",
                       "switch", "case", "break", "continue", "of", "in", "this"],
        "typescript": ["function", "const", "let", "var", "interface", "type", "if", "else",
                       "for", "while", "return", "class", "extends", "new", "import",
                       "from", "export", "default", "async", "await", "try", "catch",
                       "finally", "throw", "true", "false", "null", "undefined", "switch",
                       "case", "break", "continue", "of", "in", "this", "implements",
                       "readonly", "public", "private", "protected", "as"],
        "bash": ["if", "then", "else", "elif", "fi", "for", "while", "do", "done", "case",
                 "esac", "function", "return", "local", "export", "echo", "cd", "set",
                 "shift", "exit", "in"],
        "json": ["true", "false", "null"],
        "go": ["func", "package", "import", "var", "const", "type", "struct", "interface",
               "map", "chan", "go", "defer", "if", "else", "for", "range", "return",
               "switch", "case", "default", "break", "continue", "true", "false", "nil",
               "error", "string", "int", "bool"],
        "rust": ["fn", "let", "mut", "if", "else", "for", "while", "loop", "match",
                 "return", "struct", "enum", "impl", "trait", "pub", "use", "mod",
                 "self", "Self", "true", "false", "Some", "None", "async", "await",
                 "move", "where", "as", "in", "ref"],
    ]

    /// Die Token des Codes in der Reihenfolge ihres Auftretens. Überlappungen
    /// gibt es nicht: Kommentare und Strings verschlucken den Rest.
    public static func tokens(in code: String, language: String) -> [Token] {
        let lang = language.lowercased()
        let words = keywords[lang] ?? []
        var parts = [
            "(?<comment>//[^\\n]*|#[^\\n]*|--[^\\n]*|/\\*[\\s\\S]*?\\*/)",
            "(?<string>\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'|`(?:[^`])*`)",
            "(?<number>\\b[0-9][0-9_]*(?:\\.[0-9_]+)?\\b)",
        ]
        if !words.isEmpty {
            let joined = words.map(escape).sorted().joined(separator: "|")
            parts.append("(?<keyword>\\b(?:\(joined))\\b)")
        }
        let pattern = parts.joined(separator: "|")
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = code as NSString
        let matches = re.matches(in: code, range: NSRange(location: 0, length: ns.length))
        var tokens: [Token] = []
        for m in matches {
            let kind: TokenKind
            if m.range(withName: "comment").location != NSNotFound { kind = .comment }
            else if m.range(withName: "string").location != NSNotFound { kind = .string }
            else if m.range(withName: "number").location != NSNotFound { kind = .number }
            else { kind = .keyword }
            guard let r = Range(m.range, in: code) else { continue }
            tokens.append(Token(range: r, kind: kind))
        }
        return tokens
    }

    private static func escape(_ word: String) -> String {
        var out = ""
        for ch in word {
            if ".^$*+?()[]{}|\\/\n".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}