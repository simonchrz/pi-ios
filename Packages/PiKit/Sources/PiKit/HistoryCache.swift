import Foundation
import PiProto
import Synchronization

/// Speichert den Verlauf je pi-Session (als History-Protobuf), damit ein
/// Chat beim Öffnen sofort da ist. Danach fragt der Client nur nach, was
/// seit dem letzten Eintrag dazukam (HistoryRequest.after_entry_id).
public protocol HistoryCache: Sendable {
    func load(session: String) -> Data?
    func store(_ data: Data, session: String)
    func removeAll()
}

/// Nur im Speicher, für Tests und wenn nichts auf die Platte soll.
public final class MemoryHistoryCache: HistoryCache {
    private let entries = Mutex<[String: Data]>([:])

    public init() {}

    public func load(session: String) -> Data? { entries.withLock { $0[session] } }
    public func store(_ data: Data, session: String) { entries.withLock { $0[session] = data } }
    public func removeAll() { entries.withLock { $0 = [:] } }
}

/// Eine Datei je Session im Caches-Ordner der App: iOS darf sie bei
/// Platzmangel löschen, dann wird der Verlauf eben wieder ganz geholt.
public struct FileHistoryCache: HistoryCache {
    public let directory: URL
    /// So viele Sessions bleiben gespeichert; die am längsten nicht
    /// geschriebenen fallen weg.
    public let maxSessions: Int

    public init(directory: URL? = nil, maxSessions: Int = 40) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("history", isDirectory: true)
        self.maxSessions = max(1, maxSessions)
    }

    public func load(session: String) -> Data? {
        try? Data(contentsOf: file(session))
    }

    public func store(_ data: Data, session: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(session), options: .atomic)
        prune()
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    func file(_ session: String) -> URL {
        // pis Session-IDs sind UUIDs; alles andere wird für den Dateinamen ersetzt.
        let safe = String(session.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_"
        })
        return directory.appendingPathComponent(safe).appendingPathExtension("pb")
    }

    private func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > maxSessions else { return }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(maxSessions) {
            try? fm.removeItem(at: url)
        }
    }
}

enum HistoryMerge {
    /// So viele Einträge behält der gespeicherte Verlauf, wie der Chat.
    static let limit = Chat.limit

    /// Der gespeicherte Verlauf nach einer Antwort auf einen HistoryRequest
    /// nach `after`: bei `from_entry` der alte bis zu diesem Eintrag plus die
    /// neuen, sonst die Antwort. nil, wenn sich das nicht sicher
    /// zusammensetzen lässt (der Eintrag fehlt im gespeicherten Verlauf);
    /// dann bleibt der alte, er ist weiter ein gültiger Anfang.
    static func merge(cached: History?, reply: History, after: String?) -> History? {
        var merged = reply
        if reply.fromEntry {
            guard let after, let cached,
                  let at = cached.items.lastIndex(where: { $0.entryID == after }) else { return nil }
            merged.items = Array(cached.items[...at]) + reply.items
            merged.truncated = cached.truncated
        }
        merged.fromEntry = false
        merged.requestID = ""
        return trimmed(merged)
    }

    /// Höchstens `limit` Einträge, die neuesten.
    static func trimmed(_ history: History) -> History {
        guard history.items.count > limit else { return history }
        var h = history
        h.items = Array(h.items.suffix(limit))
        h.truncated = true
        return h
    }
}
