import Foundation

/// Zieht beim Streaming den sichtbaren Text gleichmäßig hinter dem
/// empfangenen her.
///
/// Die PiRC-Extension bündelt Tokens zu Deltas (alle 50 ms), und über WLAN
/// kommen die zusätzlich unregelmäßig an. Direkt angezeigt springt der Text
/// stoßweise. `TextReveal` gibt pro Frame einen Teil des Rückstands frei:
/// viel, wenn viel aussteht, sonst ein Zeichen. So bleibt der Text höchstens
/// Sekundenbruchteile hinter dem Empfangenen.
public struct TextReveal: Sendable, Equatable {
    /// Zeitkonstante, mit der der Rückstand beim Streaming abgebaut wird.
    /// Nach 0,3 s sind von einem Schub weniger als 3 % übrig.
    public static let streamingTau: TimeInterval = 0.08
    /// Nach dem Ende der Nachricht schneller aufholen.
    public static let finishedTau: TimeInterval = 0.03
    /// Längster Frame, der zählt; nach einer Pause springt der Text nicht.
    public static let maxFrame: TimeInterval = 1.0 / 30

    /// UTF-8-Länge des sichtbaren Anfangs, immer auf einer Zeichengrenze.
    public private(set) var shownUTF8: Int

    /// Zeigt `text` sofort ganz; nur was danach dazukommt, wird nachgezogen.
    public init(showing text: String) {
        shownUTF8 = text.utf8.count
    }

    public func isCaughtUp(with text: String) -> Bool {
        shownUTF8 >= text.utf8.count
    }

    /// Rückt um einen Frame der Länge `dt` vor und gibt den sichtbaren Teil zurück.
    public mutating func advance(in text: String, by dt: TimeInterval, streaming: Bool) -> Substring {
        let utf8 = text.utf8
        guard shownUTF8 < utf8.count else {
            shownUTF8 = utf8.count
            return text[...]
        }
        let start = Self.characterBoundary(in: text, atOrBefore: utf8.index(utf8.startIndex, offsetBy: shownUTF8))
        let backlog = text.distance(from: start, to: text.endIndex)
        let tau = streaming ? Self.streamingTau : Self.finishedTau
        let frame = min(max(dt, 0), Self.maxFrame)
        let share = 1 - exp(-frame / tau)
        // Zweimal im selben Frame ausgewertet: nicht weiterrücken.
        let step = frame > 0 ? min(backlog, max(1, Int((Double(backlog) * share).rounded(.up)))) : 0
        let end = text.index(start, offsetBy: step)
        shownUTF8 = utf8.distance(from: utf8.startIndex, to: end)
        return text[..<end]
    }

    /// Hat sich der Text nicht nur verlängert, liegt die alte Position
    /// eventuell mitten in einem Zeichen: auf dessen Anfang zurück.
    private static func characterBoundary(in text: String, atOrBefore index: String.Index) -> String.Index {
        var i = index
        while String.Index(i, within: text) == nil, i > text.startIndex {
            i = text.utf8.index(before: i)
        }
        return i
    }
}
