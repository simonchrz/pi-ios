import Foundation

/// Ein Ordner, in dem pi schon lief, und wann zuletzt.
public struct FolderUse: Equatable, Sendable {
    public var path: String
    public var lastUsed: Date?

    public init(path: String, lastUsed: Date?) {
        self.path = path
        self.lastUsed = lastUsed
    }
}

/// Ein Ordner im Baum der bekannten Ordner eines Rechners.
public struct FolderNode: Identifiable, Hashable, Sendable {
    /// Absolut, ohne abschließenden Schrägstrich ("/" für die Wurzel).
    public var path: String
    public var name: String
    /// Wie die App ihn zeigt: unter dem Home-Ordner als `~/…`.
    public var displayPath: String
    /// Die Unterordner: zuletzt benutzte zuerst, dann alphabetisch.
    public var children: [FolderNode]
    /// pi lief schon in genau diesem Ordner.
    public var hadSessions: Bool
    /// Die jüngste Benutzung in diesem Ordner oder darunter.
    public var lastUsed: Date?

    public var id: String { path }
}

/// Baut aus den Ordnern früherer und laufender Sessions einen Baum zum
/// Durchtippen. Das Protokoll kann keine Ordner des Rechners auflisten, also
/// enthält der Baum nur Ordner, in denen pi lief, und deren Elternordner:
/// unter dem Home-Ordner bis zu ihm (`~`), sonst bis `/`.
public enum FolderTree {
    /// Der Home-Ordner, wie ihn die meisten Pfade zeigen (`/Users/x`, `/home/x`).
    public static func inferHome(_ paths: [String]) -> String? {
        var counts: [String: Int] = [:]
        for p in paths {
            let parts = p.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[0] == "Users" || parts[0] == "home" {
                counts["/\(parts[0])/\(parts[1])", default: 0] += 1
            }
        }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    /// Ein absoluter Pfad ohne doppelte und abschließende Schrägstriche,
    /// `.` und `..` aufgelöst, `~` durch `home` ersetzt; nil, wenn er nicht
    /// absolut ist.
    public static func normalize(_ raw: String, home: String?) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" || path.hasPrefix("~/") {
            guard let home else { return nil }
            path = home + path.dropFirst()
        }
        guard path.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// `~/…` für Pfade unter `home`.
    public static func display(_ path: String, home: String?) -> String {
        guard let home else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Die Wurzeln: der Home-Ordner und, für Ordner außerhalb, `/`. Leere
    /// Wurzeln fehlen.
    public static func build(_ uses: [FolderUse], home: String?) -> [FolderNode] {
        struct Info {
            var hadSessions = false
            var lastUsed: Date?
        }
        var info: [String: Info] = [:]
        let homePath = home.flatMap { normalize($0, home: nil) }

        func touch(_ path: String, used: Bool, at date: Date?) {
            var i = info[path] ?? Info()
            if used { i.hadSessions = true }
            if let date, i.lastUsed.map({ date > $0 }) ?? true { i.lastUsed = date }
            info[path] = i
        }

        for use in uses {
            guard let path = normalize(use.path, home: homePath) else { continue }
            touch(path, used: true, at: use.lastUsed)
            // Die Elternordner bis zur Wurzel ihrer Gruppe.
            let root = homePath.flatMap { path == $0 || path.hasPrefix($0 + "/") ? $0 : nil } ?? "/"
            var parent = path
            while parent != root {
                parent = (parent as NSString).deletingLastPathComponent
                touch(parent, used: false, at: use.lastUsed)
            }
        }

        func node(_ path: String) -> FolderNode {
            let prefix = path == "/" ? "/" : path + "/"
            let children = info.keys
                .filter { $0 != path && $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
                // Der Home-Ordner hat seine eigene Wurzel.
                .filter { $0 != homePath }
                .map(node)
                .sorted(by: before)
            let i = info[path] ?? Info()
            let name = path == "/" ? "/" : (path == homePath ? "~" : (path as NSString).lastPathComponent)
            return FolderNode(path: path, name: name, displayPath: display(path, home: homePath),
                              children: children, hadSessions: i.hadSessions, lastUsed: i.lastUsed)
        }

        func inHome(_ path: String) -> Bool {
            homePath.map { path == $0 || path.hasPrefix($0 + "/") } ?? false
        }
        var roots: [FolderNode] = []
        if let homePath, info[homePath] != nil { roots.append(node(homePath)) }
        if info.keys.contains(where: { !inHome($0) }) { roots.append(node("/")) }
        return roots
    }

    /// Zuletzt benutzte zuerst, unbenutzte danach alphabetisch.
    private static func before(_ a: FolderNode, _ b: FolderNode) -> Bool {
        switch (a.lastUsed, b.lastUsed) {
        case let (x?, y?) where x != y: return x > y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
