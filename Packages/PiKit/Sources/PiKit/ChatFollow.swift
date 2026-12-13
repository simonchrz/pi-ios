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
    ///
    /// Kommt das Scrollen zur Ruhe, während die Ansicht hinter dem Ende
    /// steht, geht es jetzt zurück ans Ende: Schrumpfte der Verlauf, während
    /// Simon noch zog oder der Schwung auslief, hat `contentResized` das
    /// ausgelassen, und keine weitere Größenänderung holt es nach.
    @discardableResult
    public mutating func phaseChanged(to new: Phase) -> Scroll {
        let old = phase
        phase = new
        // Nur nach eigenem Scrollen. Ein Ruhig-Melden ohne Scrollen davor
        // (etwa beim Push-Übergang des Wiederöffnens) ließ den Chat sonst
        // wieder folgen, obwohl er an die Lesestelle zurück sollte.
        if new == .idle, old == .user { following = atBottom }
        return new == .idle ? backFromPastEnd : .stay
    }

    /// Ob das ScrollView bei Größenänderungen das Ende festhält
    /// (`defaultScrollAnchor(.bottom, for: .sizeChanges)`). Solange man
    /// folgt, hält SwiftUI selbst unten, ob Text nachwächst oder Zeilen in
    /// eine Tool-Gruppe klappen. Ein `scrollTo` je Höhenänderung schaukelte
    /// sich mit der LazyVStack auf: Jeder Sprung ans Ende lässt sie andere
    /// Zeilen messen, ihre geschätzte Gesamthöhe ändert sich, das meldet die
    /// nächste Größenänderung, und so weiter, viele Male pro Sekunde. Liest
    /// man weiter oben, hält nichts das Ende: Eine angetippte Kopfzeile
    /// bleibt, wo sie ist.
    public var anchorsEnd: Bool { following }

    /// Inhalt oder sichtbare Höhe haben sich geändert. Unten bleiben
    /// erledigt der Anker (`anchorsEnd`); hier bleibt nur der Fall, dass die
    /// Ansicht hinter dem Ende steht (`isPastEnd`), etwa nach dem Zuklappen
    /// einer Gruppe, während man nicht folgte: Dann zeigt der Verlauf nur
    /// leere Fläche, also zurück ans Ende. Nur nicht, solange Simon selbst
    /// scrollt (Nachfedern am Ende).
    public mutating func contentResized(pastEnd: Bool) -> Scroll {
        self.pastEnd = pastEnd
        return backFromPastEnd
    }

    /// Die Ansicht kam hinter das Ende oder wieder davor, auch ohne dass
    /// sich eine Höhe änderte (der Versatz allein, etwa am Ende einer
    /// Animation). Bisher prüfte nur `contentResized`; stand die Ansicht
    /// erst danach hinter dem Ende, blieb sie dort.
    public mutating func pastEndChanged(_ pastEnd: Bool) -> Scroll {
        self.pastEnd = pastEnd
        return backFromPastEnd
    }

    /// Ob die Ansicht zuletzt hinter dem Ende stand (`isPastEnd`).
    public private(set) var pastEnd = false

    /// Zurück ans Ende, wenn die Ansicht dahinter steht, außer Simon
    /// scrollt gerade selbst (Nachfedern am Ende). Scrollt nie, solange die
    /// Ansicht davor steht: Ein `scrollTo` je Größenänderung schaukelte sich
    /// mit der LazyVStack auf (siehe `anchorsEnd`).
    var backFromPastEnd: Scroll {
        pastEnd && phase != .user ? .toEnd : .stay
    }

    /// Ob die Ansicht hinter dem Ende des Inhalts steht: Der Versatz liegt
    /// über dem größten, den das ScrollView selbst zuließe. Die Insets
    /// zählen mit, sonst gälte schon das normale Ende über dem Eingabefeld
    /// (unteres Inset) als dahinter. Ein kurzer Verlauf steht nie dahinter.
    public static func isPastEnd(offsetY: Double, contentHeight: Double, visibleHeight: Double,
                                 insetTop: Double, insetBottom: Double) -> Bool {
        let maxOffset = max(contentHeight + insetBottom - visibleHeight, -insetTop)
        return offsetY > maxOffset + 1
    }

    /// Die Zahl der Einträge hat sich geändert. Beim Wiederbetreten kommt
    /// der Verlauf nacheilend herein; danach reißen neue Einträge Simon nur
    /// mit, solange er folgt.
    public mutating func itemCountChanged(to count: Int) -> Scroll {
        guard count > 0, initialLoad || following else { return .stay }
        if initialLoad { following = true }
        return .toEnd
    }

    /// Der Chat erscheint. `resume`: die beim Verlassen gemerkte
    /// Lesestelle, nur wenn ihre Zeile noch im Verlauf steht.
    ///
    /// Mit Lesestelle geht es dorthin zurück (die Antwort), und es wird nicht
    /// gefolgt: Was inzwischen dazukam, zieht nicht ans Ende, auch nicht der
    /// Ladeschluss; der Knopf „Zum Ende“ erscheint.
    ///
    /// Ohne: Lädt der Verlauf noch, holt `loadingChanged` nachher ans Ende.
    /// Ist er schon da (Wiederöffnen einer Session, die verbunden blieb),
    /// steht das ScrollView von selbst am Ende (`ScrollPosition(edge:
    /// .bottom)`, Anker für den ersten Versatz), und es bleibt beim Ende:
    /// kein `scrollTo` im ersten Frame. Das kam vor dem Push-Übergang, der
    /// den Versatz danach zurücksetzt und erst dann die Insets
    /// (Navigationsleiste, Eingabefeld) setzt; nach dem `scrollTo` hielt der
    /// Anker für Größenänderungen das Ende dabei nicht mehr, und der Verlauf
    /// stand eine Zeile und mehr vor dem Ende (13.12.).
    public mutating func appeared(loading: Bool, resume: ReadingSpot? = nil) -> ReadingSpot? {
        if let resume {
            initialLoad = false
            following = false
            return resume
        }
        if !loading { initialLoad = false }
        return nil
    }

    /// Wie viele Schritte (je ein Frame) `ChatTranscript` höchstens zur
    /// Lesestelle geht, und wie viele ruhige Frames als angekommen gelten.
    public static let resumeSteps = 150
    public static let resumeSettledFrames = 5

    /// Was beim Verlassen als Lesestelle bleibt: nichts, wer am Ende
    /// folgte (der kommt wieder ans Ende), sonst die oberste Zeile.
    public func leaving(at spot: ReadingSpot?) -> ReadingSpot? {
        following && atBottom ? nil : spot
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

    /// Wie oft und in welchem Abstand (ms) `ChatTranscript` nachfasst,
    /// solange die LazyVStack keine Zeile baut (`isBlank`).
    public static let blankRetries = 20
    public static let blankRetryMs = 150

    /// Ob der Versuch (ab 1 gezählt) die LazyVStack neu aufbaut statt nur
    /// zu springen. Die ersten beiden springen nur (das reichte am 10.12.
    /// in 9 von 11 Fällen), danach jeder dritte: Ein Neubau vergisst alle
    /// Höhenschätzungen und baut an der aktuellen Stelle. Kamen Einträge im
    /// Hintergrund (18:19), half kein Sprung, 20 Versuche lang.
    public static func rebuildsOnBlank(attempt: Int) -> Bool {
        attempt >= 3 && (attempt - 3) % 3 == 0
    }

    /// Ob der Verlauf weiß ist: Es gibt Einträge, aber die LazyVStack hat
    /// keine einzige Zeile gebaut. Das passiert, wenn sie ihre Höhe grob
    /// falsch schätzt (eine riesige Zeile, gemessen allein, lässt sie alle
    /// anderen ebenso hoch schätzen: aus 28 000 werden 234 000 Punkte) und
    /// der Anker am Ende die Ansicht an das geschätzte Ende setzt. Dort baut
    /// sie nichts, bis die Schätzung nach vielen Sekunden wieder stimmt.
    /// Ein Sprung zu einer bestimmten Zeile zwingt sie, diese zu bauen.
    ///
    /// `rowInView`: ob gerade eine Zeile im Bild gemessen wurde. Dann ist
    /// der Verlauf nicht weiß, auch wenn die Zählung 0 sagt: Nach dem
    /// Wiederöffnen in der NavigationSplitView meldet SwiftUI die Zeilen
    /// gleich nach dem Erscheinen als verschwunden, ohne neues `onAppear`,
    /// und die Zählung bleibt 0, obwohl Zeilen zu sehen sind (13.12.).
    public static func isBlank(builtRows: Int, itemCount: Int, rowInView: Bool = false) -> Bool {
        builtRows <= 0 && itemCount > 0 && !rowInView
    }
}
