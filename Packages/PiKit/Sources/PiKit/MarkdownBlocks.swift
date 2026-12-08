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
    case table(header: [String], rows: [[String]])

    public static func parse(_ text: String) -> [MarkdownBlock] {
        scan(text[...]).blocks
    }

    /// Wie `parse`, dazu die letzte Stelle, an der das Lesen ohne Zustand neu
    /// beginnen kann (Zeilenanfang außerhalb von Codeblock und Absatz), als
    /// UTF-8-Länge des Textes davor, und wie viele Blöcke davor fertig sind.
    static func scan(_ text: Substring) -> (blocks: [MarkdownBlock], safeUTF8: Int, safeCount: Int) {
        var out: [MarkdownBlock] = []
        var para: [Substring] = []
        var tableBuf: [Substring] = []
        var code: [Substring]?
        var language = ""
        var offset = 0
        var safe = (utf8: 0, count: 0)

        /// Gesammelte Zeilen auswerten: Zwei oder mehr mit Trenner sind eine
        /// Tabelle, sonst gehöten sie zum Absatz.
        func resolveTable() {
            guard !tableBuf.isEmpty else { return }
            if tableBuf.count >= 2, isTableSeparator(tableBuf[1]) {
                let header = tableCells(tableBuf[0])
                let rows = tableBuf.dropFirst(2).map(tableCells)
                out.append(.table(header: header, rows: rows))
            } else {
                para.append(contentsOf: tableBuf)
            }
            tableBuf = []
        }

        func flush() {
            resolveTable()
            let joined = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.paragraph(joined)) }
            para = []
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if code == nil, para.isEmpty, tableBuf.isEmpty { safe = (offset, out.count) }
            offset += line.utf8.count + 1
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
                resolveTable()
                flush()
                language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                code = []
            } else if let level = headingLevel(trimmed) {
                resolveTable()
                flush()
                out.append(.heading(level: level, text: String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.isEmpty {
                flush()
            } else if line.contains("|") {
                tableBuf.append(line)
            } else {
                resolveTable()
                para.append(line)
            }
        }
        flush()
        if let code { out.append(.code(language: language, code: code.joined(separator: "\n"))) }
        return (out, safe.utf8, safe.count)
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    /// Eine Zeile nur aus Trennern und senkrechten Strichen, mit mindestens
    /// einem Strich: die Trennzeile unter dem Kopf einer Tabelle.
    private static func isTableSeparator(_ line: Substring) -> Bool {
        guard line.contains("-") else { return false }
        return Set(line).isSubset(of: Set("-:| "))
    }

    private static func tableCells(_ line: Substring) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t = String(t.dropFirst()) }
        if t.hasSuffix("|") { t = String(t.dropLast()) }
        return t.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Zerlegt Text, der beim Streaming hinten wächst, ohne den fertigen Anfang
/// bei jedem Frame neu zu lesen: Blöcke vor der letzten sicheren Stelle
/// werden übernommen, nur der Rest wird gelesen. Ändert sich der Anfang,
/// wird alles neu gelesen. Das Ergebnis ist immer dasselbe wie `parse`.
public final class MarkdownParser {
    private var text = ""
    /// Fertige Blöcke vor `stableUTF8`.
    private var stable: [MarkdownBlock] = []
    private var stableUTF8 = 0
    private var last: [MarkdownBlock] = []

    public init() {}

    public func blocks(for new: String) -> [MarkdownBlock] {
        if new.utf8.count == text.utf8.count, new == text { return last }
        let keeps = stableUTF8 > 0 && new.utf8.count >= stableUTF8
            && new.utf8.prefix(stableUTF8).elementsEqual(text.utf8.prefix(stableUTF8))
        if !keeps {
            stable = []
            stableUTF8 = 0
        }
        let start = new.utf8.index(new.utf8.startIndex, offsetBy: stableUTF8)
        let tail = MarkdownBlock.scan(new[start...])
        last = stable + tail.blocks
        stable += tail.blocks.prefix(tail.safeCount)
        stableUTF8 += tail.safeUTF8
        text = new
        return last
    }
}
