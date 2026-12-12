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

    /// Ob eine Feldänderung in den Chip wandert. Text, den die App selbst
    /// ins Feld schreibt (`programmatic`, etwa beim Abzweigen oder nach
    /// einem Sendefehler), bleibt im Feld, auch wenn er lang ist.
    public static func collapsesIntoChip(old: String, new: String, programmatic: String?) -> Bool {
        if let programmatic, new == programmatic { return false }
        return pastedInField(old: old, new: new)
    }

    /// Was nach einem fehlgeschlagenen Senden zurück in Feld und Chip kommt.
    /// Inzwischen Getipptes bleibt stehen (`text` nil: Feld nicht anfassen);
    /// ein inzwischen eingefügter Chip wird hinter den alten gehängt.
    public static func restore(typed: String, chip: String?, field: String,
                               currentChip: String?) -> (text: String?, chip: String?) {
        let text: String? = field.isEmpty && !typed.isEmpty ? typed : nil
        guard let chip, !chip.isEmpty else { return (text, currentChip) }
        guard let currentChip, !currentChip.isEmpty else { return (text, chip) }
        return (text, mergeChips(chip, currentChip))
    }

    /// Größe aller Dateien eines Prompts zusammen. Die Bytes liegen beim
    /// Senden im Speicher und gehen auf einmal in die Outbox.
    public static let maxFileBytes = 25 << 20

    /// Ob eine Datei mit `size` Bytes noch zu den schon angehängten passt.
    public static func fileFits(size: Int, existing: [Int]) -> Bool {
        size >= 0 && existing.reduce(size, +) <= maxFileBytes
    }

    /// Meldung, wenn eine Datei zusammen mit den anderen über das Gesamtlimit
    /// wächst.
    public static func tooLargeMessage(name: String) -> String {
        let limit = ByteCountFormatter.string(fromByteCount: Int64(maxFileBytes), countStyle: .file)
        return "„\(name)“ ist zu groß: Dateien dürfen zusammen höchstens \(limit) haben."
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

    /// Was ein Prompt mit Chip tatsächlich verschickt.
    public struct Outgoing: Equatable, Sendable {
        /// Der Prompt-Text.
        public var text: String
        /// Der Chip als Textdatei, wenn er nicht in den Prompt passt.
        public var chipFile: PreparedFile?
    }

    /// Der Name der Datei, als die ein zu großer Chip mitgeht.
    public static let chipFileName = "Eingefügter Text.txt"

    /// Der Chip steht vor dem Prompt, solange beides zusammen höchstens
    /// `limit` Bytes hat. Sonst geht er als Textdatei mit (wenn die Session
    /// Dateien annimmt), statt am Frame-Limit des Relays zu scheitern.
    public static func outgoing(prompt: String, chip: String?, limit: Int, acceptsFiles: Bool) -> Outgoing {
        let inline = outgoing(prompt: prompt, chip: chip)
        guard let chip, !chip.isEmpty, acceptsFiles, inline.utf8.count > limit else {
            return Outgoing(text: inline, chipFile: nil)
        }
        let file = PreparedFile(name: chipFileName, mimeType: "text/plain", data: Data(chip.utf8))
        return Outgoing(text: prompt, chipFile: file)
    }

    /// Was ein Tipp auf Senden auslöst.
    public enum SendDecision: Equatable, Sendable {
        /// Nichts zu senden.
        case nothing
        /// Als Prompt senden (Chip, Bilder und Dateien mit).
        case prompt(String)
        /// Ein eingebauter Befehl; das Feld wird geleert.
        case command(SlashAction)
        /// Nicht senden, sondern erklären; "Als Text senden" schickt `text`.
        case refuse(message: String, text: String)
    }

    /// Entscheidet, was mit der Eingabe passiert. `hasAttachments`: Bilder
    /// oder Dateien hängen an.
    public static func decide(input: String, hasAttachments: Bool, chip: String?,
                              remote: [SlashCommand]?, takes: (String) -> Bool) -> SendDecision {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty || hasAttachments || !(chip?.isEmpty ?? true) else { return .nothing }
        switch SlashCommands.parse(prompt, remote: remote, takes: takes) {
        case .text:
            return .prompt(prompt)
        case .action(.prompt(let command)):
            // Befehl einer Extension, ein Prompt-Template oder ein Skill.
            return .prompt(command)
        case .action(let action):
            guard !hasAttachments else {
                return .refuse(message: "Bilder und Dateien lassen sich nicht mit einem Befehl senden.", text: prompt)
            }
            return .command(action)
        case .refused(let why):
            // Mit Anhängen ist es eher ein Text, der mit / beginnt.
            return hasAttachments ? .prompt(prompt) : .refuse(message: why, text: prompt)
        }
    }

    /// Ob überhaupt etwas gesendet werden kann.
    public static func canSend(text: String, attachments: Int, files: Int, chip: String?,
                               sending: Bool, ready: Bool) -> Bool {
        let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || attachments > 0 || files > 0 || !(chip?.isEmpty ?? true)
        return hasContent && !sending && ready
    }
}