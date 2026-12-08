import Foundation

/// Wie voll das Kontextfenster einer Session ist: Farbe des Balkens im
/// Chat-Kopf und ab wann die App zum Kompaktieren rät.
public enum ContextLevel: Int, Comparable, Sendable {
    case normal, high, critical

    /// Ab hier rät die App zum Kompaktieren.
    public static let highFrom = 0.8
    /// Ab hier kompaktiert pi meist bald von selbst oder bricht ab.
    public static let criticalFrom = 0.95

    public init(use: Double) {
        self = use >= Self.criticalFrom ? .critical : use >= Self.highFrom ? .high : .normal
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Der Hinweis „Kontext fast voll“ über dem Eingabefeld. Er erscheint ab
/// `ContextLevel.high`, wenn pi kompaktieren kann und es nicht schon tut.
/// „Später“ blendet ihn aus, bis der Kontext um `remindStep` weiter gewachsen
/// ist oder die nächste Stufe erreicht; fällt er unter die Schwelle (etwa
/// nach dem Kompaktieren), zählt das nächste Erreichen wieder neu.
public struct ContextHint: Equatable, Sendable {
    public static let remindStep = 0.05

    /// Füllstand beim letzten „Später“.
    public private(set) var dismissedAt: Double?

    public init() {}

    public func shows(use: Double?, compacting: Bool, canCompact: Bool) -> Bool {
        guard let use, canCompact, !compacting else { return false }
        let level = ContextLevel(use: use)
        guard level >= .high else { return false }
        guard let dismissedAt else { return true }
        return use >= dismissedAt + Self.remindStep || level > ContextLevel(use: dismissedAt)
    }

    public mutating func dismiss(at use: Double) {
        dismissedAt = use
    }

    /// Mit jedem neuen Füllstand aufrufen.
    public mutating func update(use: Double?) {
        guard let use, ContextLevel(use: use) < .high else { return }
        dismissedAt = nil
    }
}
