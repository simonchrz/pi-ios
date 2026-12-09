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
        scan(normalizedLineEnds(text)[...]).blocks
    }

    /// CRLF und einzelnes CR als Zeilenende wie LF. Ohne das bliebe Text mit
    /// CRLF ein einziger Absatz: In Swift ist „\r\n“ ein Zeichen und trennt
    /// beim Zerlegen an „\n“ keine Zeilen.
    static func normalizedLineEnds(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Wie `parse`, dazu die letzte Stelle, an der das Lesen ohne Zustand neu
    /// beginnen kann (Zeilenanfang außerhalb von Codeblock und Absatz), als
    /// UTF-8-Länge des Textes davor, und wie viele Blöcke davor fertig sind.
    static func scan(_ text: Substring) -> (blocks: [MarkdownBlock], safeUTF8: Int, safeCount: Int) {
        var out: [MarkdownBlock] = []
        var para: [Substring] = []
        var tableBuf: [Substring] = []
        var code: [Substring]?
        /// Länge des öffnenden Zauns: Nur ein Zaun aus mindestens so vielen
        /// Backticks schließt den Codeblock (wie in GFM). So kann ein Block
        /// mit vier Backticks ``` enthalten.
        var fence = 0
        var language = ""
        var offset = 0
        var safe = (utf8: 0, count: 0)

        func flushParagraph() {
            let joined = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.paragraph(joined)) }
            para = []
        }

        /// Gesammelte Zeilen mit senkrechtem Strich auswerten: Ab einer Zeile,
        /// auf die ein Trenner folgt, ist es eine Tabelle; was davor steht und
        /// alles ohne Trenner gehört zum Absatz. Der Absatz kommt vor der
        /// Tabelle heraus, damit ein Einleitungssatz ohne Leerzeile über ihr
        /// stehen bleibt.
        func resolveTable() {
            guard !tableBuf.isEmpty else { return }
            defer { tableBuf = [] }
            guard let sep = tableBuf.indices.dropFirst().first(where: { isTableSeparator(tableBuf[$0]) }) else {
                para.append(contentsOf: tableBuf)
                return
            }
            para.append(contentsOf: tableBuf[..<(sep - 1)])
            flushParagraph()
            let header = tableCells(tableBuf[sep - 1])
            // Wie in GFM: Die Kopfzeile bestimmt die Spaltenzahl; fehlende
            // Zellen bleiben leer, überzählige fallen weg.
            let rows = tableBuf[(sep + 1)...].map { line in
                let cells = tableCells(line)
                return Array(cells.prefix(header.count))
                    + Array(repeating: "", count: max(0, header.count - cells.count))
            }
            out.append(.table(header: header, rows: rows))
        }

        func flush() {
            resolveTable()
            flushParagraph()
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if code == nil, para.isEmpty, tableBuf.isEmpty { safe = (offset, out.count) }
            offset += line.utf8.count + 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                // Ein schließender Zaun besteht nur aus Backticks; „```swift“
                // mitten im Block ist Inhalt, kein Ende.
                if trimmed.count >= fence, trimmed.allSatisfy({ $0 == "`" }) {
                    out.append(.code(language: language, code: code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                fence = trimmed.prefix { $0 == "`" }.count
                language = String(trimmed.dropFirst(fence)).trimmingCharacters(in: .whitespaces)
                code = []
            } else if let level = headingLevel(trimmed) {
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

    /// Die Zellen einer Zeile. Ein Strich in `Code` oder als `\\|` trennt
    /// keine Zellen: Modelle schreiben so Shell-Pipes in Tabellen. Bleibt
    /// ein Backtick offen (etwa beim Streaming), zählen alle Striche.
    private static func tableCells(_ line: Substring) -> [String] {
        var t = Substring(line.trimmingCharacters(in: .whitespaces))
        if t.hasPrefix("|") { t = t.dropFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t = t.dropLast() }
        return splitCells(t, protectingCode: true) ?? splitCells(t, protectingCode: false) ?? []
    }

    /// nil, wenn `protectingCode` gilt und ein Backtick offen bleibt.
    private static func splitCells(_ t: Substring, protectingCode: Bool) -> [String]? {
        var cells: [String] = []
        var cell = ""
        var inCode = false
        var escaped = false
        for ch in t {
            if escaped {
                // `\|` wird zum Strich; andere Escapes bleiben für die
                // Inline-Formatierung stehen.
                if ch != "|" { cell.append("\\") }
                cell.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "`", protectingCode {
                inCode.toggle()
                cell.append(ch)
            } else if ch == "|", !inCode {
                cells.append(cell)
                cell = ""
            } else {
                cell.append(ch)
            }
        }
        if inCode { return nil }
        if escaped { cell.append("\\") }
        cells.append(cell)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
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

    public func blocks(for raw: String) -> [MarkdownBlock] {
        let new = MarkdownBlock.normalizedLineEnds(raw)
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
