import Foundation

/// Welche Zeilen des Verlaufs aufgeklappt sind, außerhalb der Views.
/// Eine Zeile wird neu gebaut, wenn die LazyVStack sie wegwirft oder ganz
/// neu aufgebaut wird (`ChatFollow.rebuildsOnBlank`); ein `@State` in der
/// Zeile ginge dabei verloren, und sie klappte zu.
public struct Expansion: Equatable, Sendable {
    public private(set) var open: Set<String> = []

    public init() {}

    public func isOpen(_ key: String) -> Bool { open.contains(key) }

    public mutating func set(_ key: String, open isOpen: Bool) {
        if isOpen { open.insert(key) } else { open.remove(key) }
    }

    public mutating func toggle(_ key: String) {
        set(key, open: !isOpen(key))
    }

    /// Schlüssel je Art; das Präfix trennt etwa eine Gruppe von ihrem
    /// ersten Aufruf, auch wenn beide dieselbe ID tragen.
    public enum Key {
        /// Ein Eintrag: eigene Nachricht, Tool-Aufruf, Systemnotiz.
        public static func item(_ id: String) -> String { "i:" + id }
        /// Eine Tool-Gruppe, nach ihrer Zeilen-ID.
        public static func group(_ rowID: String) -> String { "g:" + rowID }
        /// Ein Gedanke: Eintrag und Index des Blocks darin.
        public static func thinking(item id: String, block: Int) -> String { "t:\(id):\(block)" }
        /// Eine Notiz innerhalb einer Antwort (etwa Kontextüberlauf).
        public static func note(item id: String, _ tag: String) -> String { "n:\(id):\(tag)" }
    }
}
