import PiKit
import SwiftUI

/// Markdown, wie Modelle es schreiben: Absätze mit Inline-Formatierung,
/// Überschriften, Listen und Codeblöcke (Aufteilung: `MarkdownBlock`).
struct MarkdownText: View {
    let revealed: RevealedText
    /// Beim Streaming zeichnet die Timeline pro Frame neu: der fertige Anfang
    /// wird nicht jedes Mal neu zerlegt (Text und sein stehender Teil).
    @State private var parser = MarkdownParser()
    @State private var settledParser = MarkdownParser()

    init(text: String) {
        revealed = RevealedText(text: text, freshUTF8: text.utf8.count, opacity: 1)
    }

    init(_ revealed: RevealedText) {
        self.revealed = revealed
    }

    var body: some View {
        let blocks = parser.blocks(for: revealed.text)
        // Die Blöcke vor dem neuesten Stück: Was davon gleich blieb, steht.
        let settled = revealed.settledPrefix.map { settledParser.blocks(for: String($0)) }
        VStack(alignment: .leading, spacing: 8) {
            // Beim Streaming ändert sich nur der letzte Block. Die anderen sind
            // gleich geblieben; .equatable() spart ihnen Parsen und Layout.
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                MarkdownBlockView(block: block, fresh: settled.flatMap { fresh(block, at: i, settled: $0) })
                    .equatable()
            }
        }
        .textSelection(.enabled)
    }

    /// Wie Block `i` eingeblendet wird, oder nil, wenn er ganz steht.
    private func fresh(_ block: MarkdownBlock, at i: Int, settled: [MarkdownBlock]) -> MarkdownBlockView.Fresh? {
        if i < settled.count - 1 || (i < settled.count && settled[i] == block) { return nil }
        return .init(before: i < settled.count ? settled[i] : nil, opacity: revealed.opacity)
    }
}

struct MarkdownBlockView: View, Equatable {
    /// Ein Block, an den gerade etwas angehängt wurde.
    struct Fresh: Equatable {
        /// Der Block vor dem neuen Stück; nil, wenn der Block ganz neu ist.
        var before: MarkdownBlock?
        var opacity: Double
    }

    let block: MarkdownBlock
    var fresh: Fresh?

    var body: some View {
        switch block {
        case .code(let language, let code):
            CodeBlock(language: language, code: code, fresh: fresh)
        case .heading(let level, let line):
            text(Self.cachedInline(line), before: fresh?.before.flatMap(\.headingText).map(Self.cachedInline))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
        case .paragraph(let para):
            text(Self.cachedInline(para), before: fresh?.before.flatMap(\.paragraphText).map(Self.cachedInline))
        case .table(let header, let rows):
            TableView(header: header, rows: rows)
        }
    }

    /// Der Text mit dem neuen Stück eingeblendet. Was schon stand, bleibt ruhig.
    private func text(_ full: AttributedString, before: AttributedString?) -> some View {
        Self.fading(full, before: before, fresh: fresh)
    }

    /// Wie `single`, aber langer Text in Stücken (`TextChunks`): Ein
    /// einzelner `Text` mit Renderer bleibt ab einigen tausend Punkten Höhe
    /// leer. Die Stücke stehen ohne Abstand untereinander, wie Zeilen.
    @ViewBuilder
    static func fading(_ full: AttributedString, before: AttributedString?, fresh: Fresh?) -> some View {
        let plain = String(full.characters)
        let parts = TextChunks.ranges(in: plain)
        if parts.count <= 1 {
            single(full, before: before, fresh: fresh)
        } else {
            // Was schon stand, zählt in Zeichen ab dem Anfang; jedes Stück
            // bekommt seinen Teil davon. Passt es nicht (Formatierung davor
            // geändert), alles ohne Einblenden, wie bei `single`.
            let old = before.map { String($0.characters) } ?? ""
            let fades = fresh != nil && plain.hasPrefix(old)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(parts, id: \.lowerBound) { r in
                    let piece = AttributedString(full[full.characters.index(full.startIndex, offsetBy: r.lowerBound)
                                                      ..< full.characters.index(full.startIndex, offsetBy: r.upperBound)])
                    let keep = min(r.count, max(0, old.count - r.lowerBound))
                    single(piece,
                           before: AttributedString(piece[..<piece.characters.index(piece.startIndex, offsetBy: keep)]),
                           fresh: fades ? fresh : nil)
                }
            }
        }
    }

    /// Ein einzelner `Text`, das neue Stück eingeblendet.
    private static func single(_ full: AttributedString, before: AttributedString?, fresh: Fresh?) -> some View {
        guard let fresh else { return Text(full).fadingIn(1) }
        let old = before.map { String($0.characters) } ?? ""
        // Hat das neue Stück die Formatierung davor verändert (etwa ein
        // schließendes **), lässt sich der alte Teil nicht abtrennen: dann
        // ohne Einblenden, statt Stehendes flackern zu lassen.
        guard String(full.characters).hasPrefix(old) else { return Text(full).fadingIn(1) }
        let split = full.characters.index(full.startIndex, offsetBy: old.count)
        return Text(settled: AttributedString(full[..<split]), fresh: AttributedString(full[split...]))
            .fadingIn(fresh.opacity)
    }

    /// Der Block, der gerade eingeblendet wird, zeichnet pro Frame neu, sein
    /// Text ändert sich aber nur mit jedem neuen Stück: Ergebnisse merken.
    private static let inlineCache = SmallCache<String, AttributedString>(capacity: 8)

    static func cachedInline(_ text: String) -> AttributedString {
        inlineCache.value(for: text, inline)
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private extension MarkdownBlock {
    var paragraphText: String? { if case .paragraph(let t) = self { t } else { nil } }
    var headingText: String? { if case .heading(_, let t) = self { t } else { nil } }
    var codeText: String? { if case .code(_, let c) = self { c } else { nil } }
}

/// Eine Markdown-Tabelle als echte Tabelle: Jede Zeile als HStack mit
/// festem Hintergrund über die ganze Breite — so reißt die Schummerung
/// nicht an Zellenrändern ab. Breite Tabellen scrollen seitlich.
struct TableView: View {
    let header: [String]
    let rows: [[String]]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Zellen-Polster (2 × 8) plus etwas Luft gegen Rundungen.
    private static let cellSlack: CGFloat = 24

    var body: some View {
        // Der Parser gleicht die Zeilen an die Kopfzeile an; fehlende Zellen
        // werden hier trotzdem leer gefüllt, damit nie ein Index fehlt.
        let columnCount = max(header.count, rows.map(\.count).max() ?? 0)
        let head = Self.cells(header, count: columnCount)
        let bodyRows = rows.map { Self.cells($0, count: columnCount) }
        let columns = widths(head: head, body: bodyRows, count: columnCount)
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<columnCount, id: \.self) { c in
                        cellView(head[c], width: columns[c], bold: true)
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle().frame(height: 1).foregroundStyle(.quaternary)
                }
                ForEach(bodyRows.indices, id: \.self) { i in
                    HStack(spacing: 0) {
                        ForEach(0..<columnCount, id: \.self) { c in
                            cellView(bodyRows[i][c], width: columns[c], bold: false)
                        }
                    }
                    .background(i % 2 == 1 ? Color.secondary.opacity(0.12) : .clear)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            // Die Karte umschließt den Inhalt; sonst steht sie über die
            // volle Breite und lässt rechts eine große Lücke.
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
        }
    }

    /// Die Zellen einer Zeile mit Inline-Formatierung, auf `count` aufgefüllt.
    /// Ohne den Cache der Absätze: Tabellen würden ihn sonst leerräumen.
    private static func cells(_ row: [String], count: Int) -> [AttributedString] {
        (0..<count).map { c in MarkdownBlockView.inline(c < row.count ? row[c] : "") }
    }

    /// Die Breite je Spalte: breiteste Zelle, Lauf für Lauf mit der Schrift
    /// gemessen, in der sie erscheint (fett, Code in Monospace, Links nur
    /// mit ihrem Text), in der aktuellen Textgröße.
    private func widths(head: [AttributedString], body: [[AttributedString]], count: Int) -> [CGFloat] {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let base = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        return (0..<count).map { c in
            var widest = Self.width(of: head[c], base: base, bold: true)
            for row in body { widest = max(widest, Self.width(of: row[c], base: base, bold: false)) }
            return ceil(widest) + Self.cellSlack
        }
    }

    private static func width(of text: AttributedString, base: UIFont, bold: Bool) -> CGFloat {
        text.runs.reduce(0) { sum, run in
            let intent = run.inlinePresentationIntent ?? []
            let strong = bold || intent.contains(.stronglyEmphasized)
            let font: UIFont
            if intent.contains(.code) {
                font = .monospacedSystemFont(ofSize: base.pointSize, weight: strong ? .bold : .regular)
            } else if strong, let descriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) {
                font = UIFont(descriptor: descriptor, size: 0)
            } else {
                font = base
            }
            let string = String(text[run.range].characters) as NSString
            return sum + string.size(withAttributes: [.font: font]).width
        }
    }

    /// Eine Zelle: Inline-Formatierung wie im Chat, feste Spaltenbreite.
    private func cellView(_ text: AttributedString, width: CGFloat, bold: Bool) -> some View {
        Text(text)
            .font(bold ? .caption.bold() : .caption)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(width: width, alignment: .leading)
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    var fresh: MarkdownBlockView.Fresh?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                MarkdownBlockView.fading(displayedHighlight,
                                         before: fresh?.before.flatMap(\.codeText).map(cachedHighlight),
                                         fresh: fresh)
                    .font(.footnote.monospaced())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    /// Der gefärbte Code, ohne beim Streaming jeden Frame den ganzen Block
    /// neu durch die Regex zu jagen: Nur der festgelegte Anfang wird gefärbt
    /// (das ist ein Cache-Treffer, er ändert sich erst wenn ein Stück
    /// festlegt), das frische Ende bleibt ungefärbt, bis es festlegt. Beim
    /// letzten Bild (alles festgelegt) ist der ganze Block gefärbt.
    private var displayedHighlight: AttributedString {
        guard let fresh else { return cachedHighlight(code) }
        guard let settledText = fresh.before?.codeText, !settledText.isEmpty,
              code.hasPrefix(settledText) else {
            // Ganzer neuer Block (oder Anfang hat sich verschoben): ohne
            // Färbung zeigen, statt pro Frame alles neu einzufärben.
            return AttributedString(code)
        }
        let settled = cachedHighlight(settledText)
        let tailStart = code.index(code.startIndex, offsetBy: settledText.count)
        return settled + AttributedString(String(code[tailStart...]))
    }

    /// Sprache links, Kopieren rechts.
    private var header: some View {
        HStack(spacing: 4) {
            Text(language).font(.caption2).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            CopyButton(text: code, label: "Code kopieren")
                .padding(.vertical, -6)
        }
    }

    /// Wie `inlineCache`: Färben kostet eine Regex über den ganzen Block.
    private static let highlightCache = SmallCache<String, AttributedString>(capacity: 8)

    private func cachedHighlight(_ text: String) -> AttributedString {
        Self.highlightCache.value(for: language + "\u{0}" + text) { _ in highlighted(text) }
    }

    /// Der Code mit Farben: Schlüsselwörter, Strings, Kommentare, Zahlen.
    private func highlighted(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        for token in SyntaxHighlighter.tokens(in: text, language: language) {
            guard let range = Range(token.range, in: attributed) else { continue }
            switch token.kind {
            case .keyword: attributed[range].foregroundColor = .accentColor
            case .string: attributed[range].foregroundColor = .init(red: 0.85, green: 0.35, blue: 0.25)
            case .comment: attributed[range].foregroundColor = .secondary
            case .number: attributed[range].foregroundColor = .init(red: 0.7, green: 0.45, blue: 0.85)
            }
        }
        return attributed
    }
}
