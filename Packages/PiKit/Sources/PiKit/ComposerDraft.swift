import Foundation
import Observation

/// Was im Eingabefeld einer Session steht: Text, eingefügter Textbaustein
/// (Chip), Bilder und Dateien. Bleibt pro Session erhalten, wenn man sie
/// verlässt; die Regeln dazu stehen hier, damit sie ohne UI testbar sind.
public struct ComposerDraft: Equatable, Sendable {
    /// Ein angehängtes Bild im Original; verkleinert wird beim Senden.
    public struct Image: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let data: Data
        public init(id: UUID = UUID(), data: Data) {
            self.id = id
            self.data = data
        }
    }

    /// Eine angehängte Datei; ihre Bytes gehen als AttachmentChunks.
    public struct File: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let name: String
        public let mimeType: String
        public let data: Data
        public init(id: UUID = UUID(), name: String, mimeType: String, data: Data) {
            self.id = id
            self.name = name
            self.mimeType = mimeType
            self.data = data
        }
        public var prepared: PreparedFile { PreparedFile(name: name, mimeType: mimeType, data: data) }
    }

    public static let maxImages = 10

    public var text = ""
    /// Großer eingefügter Text, zugeklappt statt im Feld.
    public var chip: String?
    public var images: [Image] = []
    public var files: [File] = []

    public init(text: String = "", chip: String? = nil, images: [Image] = [], files: [File] = []) {
        self.text = text
        self.chip = chip
        self.images = images
        self.files = files
    }

    public var isEmpty: Bool {
        text.isEmpty && (chip?.isEmpty ?? true) && images.isEmpty && files.isEmpty
    }

    public var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }

    public var roomForImages: Int { max(0, Self.maxImages - images.count) }

    /// Hängt ein Bild an; false, wenn schon `maxImages` dranhängen.
    @discardableResult
    public mutating func addImage(_ image: Image) -> Bool {
        guard images.count < Self.maxImages else { return false }
        images.append(image)
        return true
    }

    /// Ob eine Datei dieser Größe noch zu den angehängten passt.
    public func fileFits(size: Int) -> Bool {
        ComposerLogic.fileFits(size: size, existing: files.map(\.data.count))
    }

    /// Hängt eine Datei an; false, wenn alle zusammen zu groß würden.
    @discardableResult
    public mutating func addFile(_ file: File) -> Bool {
        guard fileFits(size: file.data.count) else { return false }
        files.append(file)
        return true
    }

    /// Ein großer Text, der ins Feld geklebt wurde, wandert in den Chip;
    /// das Feld wird leer.
    public mutating func collapseIntoChip(_ pasted: String) {
        chip = ComposerLogic.mergeChips(chip, pasted)
        text = ""
    }

    /// Text aus der Zwischenablage: lang in den Chip, kurz ans Feld.
    /// false, wenn nichts Brauchbares darin steht.
    public mutating func paste(_ clipboard: String) -> Bool {
        switch ComposerLogic.classify(clipboard: clipboard) {
        case .chip(let long):
            chip = ComposerLogic.mergeChips(chip, long)
        case .append(let short):
            text = ComposerLogic.appended(into: text, from: short)
        case .nothing:
            return false
        }
        return true
    }

    /// Nimmt Chip, Bilder und Dateien zum Senden heraus und leert das Feld.
    /// Das Ergebnis enthält, was gerade im Feld stand.
    public mutating func take() -> ComposerDraft {
        let sent = self
        self = ComposerDraft()
        return sent
    }

    /// Nach einem Sendefehler: Was gesendet werden sollte, kommt zurück,
    /// ohne inzwischen Eingegebenes zu überschreiben. `typed` ist der Text,
    /// der wirklich gesendet wurde (nach Befehlsauswertung). Gibt den neuen
    /// Feldtext zurück, wenn er sich geändert hat.
    @discardableResult
    public mutating func restore(_ sent: ComposerDraft, typed: String) -> String? {
        let back = ComposerLogic.restore(typed: typed, chip: sent.chip, field: text, currentChip: chip)
        if let restored = back.text { text = restored }
        chip = back.chip
        images = sent.images + images
        files = sent.files + files
        return back.text
    }
}

/// Die Entwürfe aller Sessions. Text und Chip überstehen auch einen
/// Neustart der App (in `UserDefaults`); Bilder und Dateien bleiben nur im
/// Speicher, sie wären dafür zu groß.
@MainActor
@Observable
public final class DraftStore {
    /// So viele gespeicherte Entwürfe höchstens; die ältesten fallen weg.
    public static let maxStored = 30
    static let defaultsKey = "composer-drafts"

    private var drafts: [String: ComposerDraft] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var stored: [String: Stored] = [:]
    /// Geschrieben wird kurz nach dem Tippen, nicht bei jedem Zeichen:
    /// Ein Chip kann groß sein.
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    static let writeDelay: Duration = .milliseconds(500)

    struct Stored: Codable, Equatable {
        var text: String
        var chip: String?
        /// Reihenfolge der letzten Änderung; die kleinste fällt zuerst weg.
        var order: Int
    }

    /// `defaults` nil: nichts speichern (Tests, Vorschauen).
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Stored].self, from: data) {
            stored = decoded
            drafts = decoded.mapValues { ComposerDraft(text: $0.text, chip: $0.chip) }
        }
    }

    public subscript(session: String) -> ComposerDraft {
        get { drafts[session] ?? ComposerDraft() }
        set {
            guard newValue != drafts[session] ?? ComposerDraft() else { return }
            drafts[session] = newValue.isEmpty ? nil : newValue
            persist(newValue, for: session)
        }
    }

    private func persist(_ draft: ComposerDraft, for session: String) {
        guard defaults != nil else { return }
        let text = draft.text
        let chip = draft.chip?.isEmpty == false ? draft.chip : nil
        if text.isEmpty, chip == nil {
            guard stored.removeValue(forKey: session) != nil else { return }
        } else {
            // Nur Bilder oder Dateien geändert: nichts zu schreiben.
            if let old = stored[session], old.text == text, old.chip == chip { return }
            let order = (stored.values.map(\.order).max() ?? 0) + 1
            stored[session] = Stored(text: text, chip: chip, order: order)
            let excess = stored.count - Self.maxStored
            if excess > 0 {
                let oldest = stored.sorted { $0.value.order < $1.value.order }.prefix(excess).map(\.key)
                for key in oldest { stored[key] = nil }
            }
        }
        pendingWrite?.cancel()
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDelay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Schreibt sofort, etwa bevor die App in den Hintergrund geht.
    public func save() {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard let defaults, let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
