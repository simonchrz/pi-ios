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

    static func fading(_ full: AttributedString, before: AttributedString?, fresh: Fresh?) -> some View {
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

    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    /// Die Breite je Spalte: längste Zelle, mit der Schrift ihrer Zeile
    /// gemessen (Kopfzeile fett), plus Zellen-Polster und Luft.
    private var widths: [CGFloat] {
        (0..<columnCount).map { c in
            var widest: CGFloat = 0
            let headerSize = (plain(header[c]) as NSString).size(withAttributes: [.font: Self.headerFont])
            widest = ceil(headerSize.width)
            for row in rows where c < row.count {
                let size = (plain(row[c]) as NSString).size(withAttributes: [.font: Self.captionFont])
                widest = max(widest, ceil(size.width))
            }
            return widest + 24
        }
    }

    private static let captionFont = UIFont.preferredFont(forTextStyle: .caption1)

    private static let headerFont: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .caption1)
        guard let traits = base.fontDescriptor.withSymbolicTraits(.traitBold) else { return base }
        return UIFont(descriptor: traits, size: 0)
    }()

    /// Der Zelltext ohne Markdown-Zeichen, für die Breite.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "*", with: "")
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            let columns = widths
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(header.enumerated()), id: \.offset) { i, cell in
                        cellView(cell, width: columns[i], bold: true)
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle().frame(height: 1).foregroundStyle(.quaternary)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { c, cell in
                            cellView(cell, width: columns[c], bold: false)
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

    /// Eine Zelle: Inline-Formatierung wie im Chat, feste Spaltenbreite.
    private func cellView(_ text: String, width: CGFloat, bold: Bool) -> some View {
        Text(MarkdownBlockView.cachedInline(text))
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
            if !language.isEmpty {
                Text(language).font(.caption2).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                MarkdownBlockView.fading(cachedHighlight(code),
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
