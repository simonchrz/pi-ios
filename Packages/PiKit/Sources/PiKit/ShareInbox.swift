import Foundation

/// Was die Teilen-Erweiterung an die App übergibt: Text, Bilder und Dateien
/// für den Entwurf einer Session. Beide liegen in derselben App Group; die
/// Erweiterung legt ab, die App holt beim Aktivieren ab.
public struct SharedItem: Codable, Equatable, Sendable, Identifiable {
    public struct File: Codable, Equatable, Sendable {
        public var name: String
        public var mimeType: String
        public var data: Data
        public init(name: String, mimeType: String, data: Data) {
            self.name = name
            self.mimeType = mimeType
            self.data = data
        }
    }

    public var id: UUID
    /// Die Session (SessionInfo.id), in deren Entwurf es soll.
    public var session: String
    public var text: String
    public var images: [Data]
    public var files: [File]

    public init(id: UUID = UUID(), session: String, text: String = "", images: [Data] = [], files: [File] = []) {
        self.id = id
        self.session = session
        self.text = text
        self.images = images
        self.files = files
    }

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty && files.isEmpty
    }
}

/// Eine Session, wie die Erweiterung sie zur Auswahl zeigt. Die App
/// schreibt die Liste, wenn sich ihre Sessions ändern.
public struct SharedSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String
    public init(id: String, title: String, subtitle: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
    }
}

/// Der gemeinsame Ordner von App und Erweiterung: die Liste der Sessions
/// und ein Eingang mit einer Datei je geteiltem Inhalt.
public struct ShareInbox: Sendable {
    public static let appGroup = "group.de.simonchrz.pi-ios"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Der Ordner in der App Group; nil, wenn sie fehlt (etwa ohne Signing).
    public static func shared() -> ShareInbox? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { ShareInbox(directory: $0.appending(path: "Share", directoryHint: .isDirectory)) }
    }

    private var inbox: URL { directory.appending(path: "Inbox", directoryHint: .isDirectory) }
    private var sessionsFile: URL { directory.appending(path: "sessions.json") }

    // MARK: Sessions

    public func writeSessions(_ sessions: [SharedSession]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(sessions).write(to: sessionsFile, options: .atomic)
    }

    public func readSessions() -> [SharedSession] {
        guard let data = try? Data(contentsOf: sessionsFile) else { return [] }
        return (try? JSONDecoder().decode([SharedSession].self, from: data)) ?? []
    }

    // MARK: Eingang

    /// Legt einen geteilten Inhalt ab; atomar, damit die App nie eine halbe
    /// Datei liest.
    public func add(_ item: SharedItem) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let data = try PropertyListEncoder().encode(item)
        try data.write(to: inbox.appending(path: "\(item.id.uuidString).plist"), options: .atomic)
    }

    /// Holt alles ab, älteste zuerst, und leert den Eingang. Unlesbares
    /// wird verworfen statt bei jedem Start wieder zu stören.
    public func drain() -> [SharedItem] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey]) else {
            return []
        }
        let sorted = urls.filter { $0.pathExtension == "plist" }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return da < db
        }
        var out: [SharedItem] = []
        for url in sorted {
            if let data = try? Data(contentsOf: url), let item = try? PropertyListDecoder().decode(SharedItem.self, from: data) {
                out.append(item)
            }
            try? fm.removeItem(at: url)
        }
        return out
    }
}

extension ComposerDraft {
    /// Übernimmt einen geteilten Inhalt: Text wie aus der Zwischenablage
    /// (lang als Chip, kurz ans Feld), Bilder und Dateien, soweit sie
    /// passen. Gibt zurück, wie viele Bilder und Dateien nicht mehr passten.
    @discardableResult
    public mutating func merge(_ item: SharedItem) -> Int {
        _ = paste(item.text)
        var dropped = 0
        for data in item.images where !addImage(Image(data: data)) { dropped += 1 }
        for file in item.files where !addFile(File(name: file.name, mimeType: file.mimeType, data: file.data)) {
            dropped += 1
        }
        return dropped
    }
}
