import Foundation

/// Wann der Chat ans Ende scrollt. Der Chat folgt dem Ende, solange Simon
/// nicht selbst nach oben gescrollt hat; das ScrollView meldet hierher, was
/// passiert, und führt aus, was zurückkommt.
public struct ChatFollow: Equatable, Sendable {
    /// Was das ScrollView tun soll.
    public enum Scroll: Equatable, Sendable {
        case stay
        /// Ans Ende springen.
        case toEnd
        /// Ans Ende, sanft nachgezogen (wachsender Text, eigener Prompt).
        case toEndAnimated
    }

    /// Wer gerade scrollt.
    public enum Phase: Equatable, Sendable {
        case idle
        /// Programmatisch (scrollTo mit Animation).
        case animating
        /// Simon selbst: ziehen, schwungvoll auslaufen.
        case user
    }

    /// So nah am Ende (in Punkten) gilt man als unten.
    public static let bottomSlack: Double = 48

    public private(set) var following = true
    public private(set) var atBottom = true
    public private(set) var phase: Phase = .idle
    /// Bis der Verlauf beim Öffnen einmal ganz da ist, geht es immer ans
    /// Ende; danach entscheidet `following`.
    public private(set) var initialLoad = true

    public init() {}

    /// Ob die sichtbare Unterkante am Ende des Inhalts steht. Ohne die
    /// unteren Insets: Mit offener Tastatur schiebt SwiftUI dort welche
    /// nach, und die Bedingung wäre nicht erreichbar.
    public static func isAtBottom(visibleMaxY: Double, contentHeight: Double) -> Bool {
        visibleMaxY >= contentHeight - bottomSlack
    }

    /// Die Unterkante kam ins Bild oder ging. Nur was Simon selbst scrollt,
    /// entscheidet übers Folgen; wachsender Inhalt allein schiebt das Ende
    /// kurz aus dem Bild.
    public mutating func bottomChanged(_ bottom: Bool) {
        atBottom = bottom
        if phase == .user { following = bottom }
    }

    /// Nur ein Scrollen, das Simon selbst beendet, entscheidet übers
    /// Folgen. Endet ein programmatisches scrollTo kurz vor dem Ende, weil
    /// die LazyVStack ihre Zeilen erst danach misst, darf das das Folgen
    /// nicht abschalten: sonst zieht nichts mehr nach.
    public mutating func phaseChanged(to new: Phase) {
        let old = phase
        phase = new
        if new == .idle, old != .animating { following = atBottom }
    }

    /// Inhalt oder sichtbare Höhe haben sich geändert (Streaming, Nachmessen
    /// der Zeilen, Tastatur): unten bleiben, wenn man folgt. Wächst der
    /// Inhalt, zieht es sanft nach. Schrumpft er (Zeilen klappen in eine
    /// Tool-Gruppe), stünde unten eine Lücke, die eine Animation erst
    /// sichtbar zuzieht: dann sofort ans Ende.
    ///
    /// `pastEnd`: Die sichtbare Unterkante steht hinter dem Ende des
    /// Inhalts. Dann zeigt der Verlauf nur leere Fläche; zurück ans Ende
    /// geht es auch, wenn man nicht folgt. Nur nicht, solange Simon selbst
    /// scrollt (Nachfedern am Ende).
    public func contentResized(shrank: Bool = false, pastEnd: Bool = false) -> Scroll {
        guard phase != .user else { return .stay }
        if pastEnd { return .toEnd }
        guard following else { return .stay }
        return shrank ? .toEnd : .toEndAnimated
    }

    /// Ob die sichtbare Unterkante hinter dem Ende des Inhalts steht
    /// (gleiche Messung wie `isAtBottom`). Ein kurzer Verlauf, der nicht
    /// den Bildschirm füllt, steht nie dahinter.
    public static func isPastEnd(visibleMaxY: Double, visibleHeight: Double, contentHeight: Double) -> Bool {
        contentHeight > visibleHeight && visibleMaxY > contentHeight + 1
    }

    /// Die Zahl der Einträge hat sich geändert. Beim Wiederbetreten kommt
    /// der Verlauf nacheilend herein; danach reißen neue Einträge Simon nur
    /// mit, solange er folgt.
    public mutating func itemCountChanged(to count: Int) -> Scroll {
        guard count > 0, initialLoad || following else { return .stay }
        if initialLoad { following = true }
        return .toEnd
    }

    /// Der Verlauf ist fertig geladen (oder lädt wieder).
    public mutating func loadingChanged(loading: Bool) -> Scroll {
        guard !loading else { return .stay }
        let first = initialLoad
        initialLoad = false
        return first || following ? .toEnd : .stay
    }

    /// Ein neuer letzter Eintrag; ein eigener Prompt holt ans Ende zurück.
    public mutating func lastItemChanged(isUser: Bool) -> Scroll {
        guard isUser else { return .stay }
        following = true
        return .toEndAnimated
    }

    /// Sprung an eine Stelle im Verlauf (Suche): dort lesen, nicht folgen.
    public mutating func jumped() {
        following = false
    }

    /// Der Knopf „Zum Ende“.
    public mutating func jumpToEnd() -> Scroll {
        following = true
        return .toEndAnimated
    }
}
