import Foundation

/// Die Rein-Logik hinter dem Eingabefeld, damit sie ohne UI testbar ist.
public enum ComposerLogic {
    /// Ab dieser Zeichenlänge wandert eingefügter Text in den zugeklappten
    /// Chip statt ins Eingabefeld.
    public static let pasteCollapseLength = 80

    /// Ob ein Feldwechsel auf eine Einfüge-Aktion hindeutet: in einem
    /// Rutsch deutlich mehr Text als vorher.
    public static func pastedInField(old: String, new: String) -> Bool {
        new.count - old.count >= pasteCollapseLength
    }

    /// Was aus einem Text aus der Zwischenablage wird.
    public enum Pasted: Equatable {
        /// Lang: als Chip zeigen.
        case chip(String)
        /// Kurz: ans Feld anhängen.
        case append(String)
        /// Nichts Brauchbares.
        case nothing
    }

    public static func classify(clipboard text: String) -> Pasted {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothing }
        return text.count >= pasteCollapseLength ? .chip(text) : .append(text)
    }

    /// Ein zweiter Einfüge-Vorgang hängt an einen vorhandenen Chip an.
    public static func mergeChips(_ first: String?, _ second: String) -> String {
        [first, second].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Wie ein kurzer eingefügter Text ins Feld kommt.
    public static func appended(into field: String, from pasted: String) -> String {
        field.isEmpty ? pasted : field + "\n" + pasted
    }

    /// Der Text, der beim Senden wirklich raus geht: der Chip vorangestellt.
    public static func outgoing(prompt: String, chip: String?) -> String {
        guard let chip, !chip.isEmpty else { return prompt }
        return chip.isEmpty ? prompt : chip + "\n\n" + prompt
    }

    /// Ob überhaupt etwas gesendet werden kann.
    public static func canSend(text: String, attachments: Int, files: Int, chip: String?,
                               sending: Bool, ready: Bool) -> Bool {
        let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || attachments > 0 || files > 0 || !(chip?.isEmpty ?? true)
        return hasContent && !sending && ready
    }
}