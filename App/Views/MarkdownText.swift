import PiKit
import SwiftUI

/// Markdown, wie Modelle es schreiben: Absätze mit Inline-Formatierung,
/// Überschriften, Listen und Codeblöcke (Aufteilung: `MarkdownBlock`).
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Beim Streaming wächst nur der letzte Block. Die anderen sind
            // gleich geblieben; .equatable() spart ihnen Parsen und Layout.
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block).equatable()
            }
        }
        .textSelection(.enabled)
    }
}

struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .code(let language, let code):
            CodeBlock(language: language, code: code)
        case .heading(let level, let line):
            Text(Self.inline(line))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
        case .paragraph(let para):
            Text(Self.inline(para))
        }
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct CodeBlock: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !language.isEmpty {
                Text(language).font(.caption2).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.footnote.monospaced())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}
