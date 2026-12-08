import Foundation
import Synchronization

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

    /// Wie Kommentare in einer Sprachfamilie aussehen.
    struct CommentStyle: OptionSet, Sendable {
        let rawValue: Int
        /// `// …` und `/* … */`
        static let slashes = CommentStyle(rawValue: 1)
        /// `# …`
        static let hash = CommentStyle(rawValue: 2)
        /// `-- …`
        static let dashes = CommentStyle(rawValue: 4)
        /// Unbekannte Sprache: alles, was häufig vorkommt.
        static let any: CommentStyle = [.slashes, .hash, .dashes]
    }

    static let comments: [String: CommentStyle] = [
        "swift": .slashes, "javascript": .slashes, "typescript": .slashes,
        "go": .slashes, "rust": .slashes, "json": [],
        "c": .slashes, "cpp": .slashes, "java": .slashes, "kotlin": .slashes,
        "csharp": .slashes, "objc": .slashes, "scala": .slashes, "dart": .slashes,
        "css": .slashes, "php": [.slashes, .hash],
        "python": .hash, "bash": .hash, "ruby": .hash, "yaml": .hash, "toml": .hash,
        "perl": .hash, "r": .hash, "dockerfile": .hash, "makefile": .hash,
        "sql": .dashes, "lua": .dashes, "haskell": .dashes,
    ]

    /// Kurz- und Zweitnamen hinter ``` auf die Sprachfamilie.
    static let aliases: [String: String] = [
        "js": "javascript", "jsx": "javascript", "mjs": "javascript", "node": "javascript",
        "ts": "typescript", "tsx": "typescript",
        "py": "python", "python3": "python",
        "sh": "bash", "zsh": "bash", "shell": "bash", "console": "bash",
        "golang": "go", "rs": "rust",
        "h": "c", "c++": "cpp", "cc": "cpp", "hpp": "cpp", "cxx": "cpp",
        "kt": "kotlin", "cs": "csharp", "c#": "csharp", "m": "objc", "objective-c": "objc",
        "rb": "ruby", "yml": "yaml", "make": "makefile", "docker": "dockerfile",
    ]

    /// Die Sprachfamilie zu einem Namen hinter ```.
    static func family(_ language: String) -> String {
        let lang = language.lowercased()
        return aliases[lang] ?? lang
    }

    /// Die Token des Codes in der Reihenfolge ihres Auftretens. Überlappungen
    /// gibt es nicht: Kommentare und Strings verschlucken den Rest.
    public static func tokens(in code: String, language: String) -> [Token] {
        guard let re = expression(for: family(language)) else { return [] }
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

    /// Beim Streaming wird derselbe Codeblock pro Frame neu gefärbt: der
    /// Ausdruck je Sprachfamilie wird deshalb nur einmal gebaut.
    private static let cache = Mutex<[String: Compiled]>([:])

    /// NSRegularExpression ist unveränderlich und threadsicher, aber nicht
    /// als Sendable markiert.
    private struct Compiled: @unchecked Sendable {
        let expression: NSRegularExpression?
    }

    /// Gebaut wird unter dem Lock: Zwei gleichzeitige Aufrufe bekommen
    /// denselben Ausdruck, statt dass einer den anderen überschreibt.
    static func expression(for family: String) -> NSRegularExpression? {
        let compiled: Compiled = cache.withLock { cache in
            if let hit = cache[family] { return hit }
            let built = Compiled(expression: try? NSRegularExpression(pattern: pattern(for: family)))
            cache[family] = built
            return built
        }
        return compiled.expression
    }

    static func pattern(for family: String) -> String {
        let style = comments[family] ?? .any
        var comment: [String] = []
        if style.contains(.slashes) { comment += ["//[^\\n]*", "/\\*[\\s\\S]*?\\*/"] }
        if style.contains(.hash) { comment.append("#[^\\n]*") }
        if style.contains(.dashes) { comment.append("--[^\\n]*") }
        var parts: [String] = []
        if !comment.isEmpty { parts.append("(?<comment>\(comment.joined(separator: "|")))") }
        // Strings enden spätestens am Zeilenende: Ein Apostroph im Text
        // (oder eine Rust-Lifetime) färbt sonst den Rest des Blocks ein.
        parts += [
            "(?<string>\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`(?:[^`])*`)",
            "(?<number>\\b[0-9][0-9_]*(?:\\.[0-9_]+)?\\b)",
        ]
        if let words = keywords[family], !words.isEmpty {
            let joined = words.map(escape).sorted().joined(separator: "|")
            parts.append("(?<keyword>\\b(?:\(joined))\\b)")
        }
        return parts.joined(separator: "|")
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