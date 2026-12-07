import Foundation

/// Ein Block in Markdown, wie Modelle es schreiben. Kein vollständiger Parser,
/// aber robust gegen halbfertigen Text beim Streaming: Ein noch offener
/// Codeblock ist ein Codeblock.
///
/// Wächst der Text, ändert sich nur der letzte Block; die übrigen bleiben
/// gleich und müssen nicht neu dargestellt werden.
public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String, code: String)

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [Substring] = []
        var code: [Substring]?
        var language = ""

        func flush() {
            let joined = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.paragraph(joined)) }
            para = []
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed.hasPrefix("```") {
                    out.append(.code(language: language, code: code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                code = []
            } else if let level = headingLevel(trimmed) {
                flush()
                out.append(.heading(level: level, text: String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.isEmpty {
                flush()
            } else {
                para.append(line)
            }
        }
        flush()
        if let code { out.append(.code(language: language, code: code.joined(separator: "\n"))) }
        return out
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }
}
