import Foundation

/// Suche im Verlauf: findet Einträge, deren sichtbarer Text den Query
/// enthält (Groß-/Kleinschreibung und Akzente egal), mit einem Knapper um den ersten
/// Treffer. Die Chat-Suche zeigt die Treffer als Liste; ein Tipp springt
/// in den Verlauf.
public enum ChatSearch {
    /// Ein Treffer: der Eintrag und ein Knapper um das Vorkommen.
    public struct Hit: Identifiable, Equatable, Sendable {
        public var itemID: String
        public var snippet: String
        public var id: String { itemID }
    }

    /// Sichttext eines Eintrags: Text- und Denk-Blöcke, Tool-Name,
    /// Argumente und Ergebnis, Zusammenfassungen, Meldungen.
    public static func text(of item: ChatItem) -> String {
        switch item.content {
        case .user(let text, _, _, _):
            return text
        case .assistant(let blocks, _, _, _, _, _):
            return blocks.map(\.text).joined(separator: "\n")
        case .tool(let name, let arguments, _, let outcome):
            var parts = [name, arguments]
            if let outcome {
                parts.append(outcome.text)
                if !outcome.diff.isEmpty { parts.append(outcome.diff) }
            }
            return parts.joined(separator: "\n")
        case .compaction(let summary, _):
            return summary
        case .branchSummary(let summary):
            return summary
        case .notification(_, let text):
            return text
        case .extensionMessage(_, let text, _):
            return text
        }
    }

    /// Alle Treffer in Chat-Reihenfolge; ein leerer Query findet nichts.
    public static func hits(query: String, in items: [ChatItem]) -> [Hit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var out: [Hit] = []
        for item in items {
            let text = Self.text(of: item)
            guard let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            out.append(Hit(itemID: item.id, snippet: Self.snippet(around: range, in: text)))
        }
        return out
    }

    /// Fenster um den Treffer: 40 Zeichen davor, 60 danach, mit Auslassungen.
    private static func snippet(around range: Range<String.Index>, in text: String) -> String {
        let from = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let to = text.index(range.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        var out = String(text[from..<to]).replacingOccurrences(of: "\n", with: " ")
        if from > text.startIndex { out = "…" + out }
        if to < text.endIndex { out += "…" }
        return out
    }
}