import Foundation

/// Lange Nachrichten im Verlauf zugeklappt zeigen: nur die ersten Zeilen,
/// „Mehr“ klappt auf. Die Regel liegt hier statt in der View, damit Tests
/// sie ohne SwiftUI prüfen können.
public enum MessageCollapse {
    /// Ab dieser Länge wird die Nachricht zugeklappt gezeigt.
    public static let collapseLength = 500
    /// Die ersten Zeilen, die im zugeklappten Zustand sichtbar bleiben.
    static let previewLines = 4

    public static func isCollapseable(_ text: String) -> Bool { text.count > collapseLength }

    /// Was die View zeigt: zugeklappt und nicht aufgeklappt nur die ersten
    /// Zeilen, sonst der ganze Text.
    public static func shown(_ text: String, expanded: Bool) -> String {
        guard isCollapseable(text), !expanded else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(previewLines)
        var out = lines.joined(separator: "\n")
        if out.count < text.count { out += "\n…" }
        return out
    }
}