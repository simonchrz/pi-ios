import Foundation

/// Bestimmt, wie viel einer gestreamten Antwort zu sehen ist.
///
/// Die PiRC-Extension schickt alle 50 ms ein paar Tokens. Direkt angezeigt
/// tröpfelt der Text Wort für Wort herein. `TextReveal` deckt ihn stattdessen
/// satz- oder zeilenweise auf, sonst nach kurzer Wartezeit bis zur letzten
/// Wortgrenze. Jedes neue Stück merkt sich, wo es beginnt und seit wann es
/// sichtbar ist, damit die Ansicht es einblenden kann.
///
/// Positionen sind UTF-8-Längen und liegen immer auf Zeichengrenzen.
public struct TextReveal: Sendable, Equatable {
    /// So lange wird ein neues Stück eingeblendet. Zugleich der Mindestabstand
    /// zwischen zwei Stücken: Das vorige ist ganz da, bevor das nächste kommt.
    public static let fadeDuration: TimeInterval = 0.22
    /// So lange wird höchstens auf ein Satzende gewartet, danach bis zur
    /// letzten Wortgrenze aufgedeckt.
    public static let maxHold: TimeInterval = 0.35
    /// So viele Zeichen werden höchstens zurückgehalten.
    public static let maxHoldCount = 160

    /// Der sichtbare Anfang des Textes.
    public private(set) var shownUTF8: Int
    /// Wo das zuletzt aufgedeckte Stück beginnt.
    public private(set) var freshUTF8: Int
    /// Seit wann es sichtbar ist.
    public private(set) var freshSince: TimeInterval
    /// Seit wann unaufgedeckter Text wartet.
    private var waitingSince: TimeInterval?

    /// Zeigt `text` sofort ganz; nur was danach dazukommt, wird aufgedeckt.
    public init(showing text: String) {
        shownUTF8 = text.utf8.count
        freshUTF8 = shownUTF8
        freshSince = -.infinity
    }

    /// Wie weit das neueste Stück eingeblendet ist, von 0 bis 1.
    public func fadeProgress(at now: TimeInterval) -> Double {
        min(1, max(0, (now - freshSince) / Self.fadeDuration))
    }

    /// Alles empfangene ist sichtbar.
    public func isCaughtUp(with text: String) -> Bool {
        shownUTF8 >= text.utf8.count
    }

    /// Alles sichtbar und fertig eingeblendet: Es gibt nichts zu animieren.
    public func isSettled(with text: String, at now: TimeInterval) -> Bool {
        isCaughtUp(with: text) && fadeProgress(at: now) >= 1
    }

    /// Rückt zum Zeitpunkt `now` vor und gibt den sichtbaren Teil zurück.
    public mutating func advance(in text: String, at now: TimeInterval, streaming: Bool) -> Substring {
        let utf8 = text.utf8
        if shownUTF8 >= utf8.count {
            // Fertig, oder der Text wurde kürzer ersetzt.
            shownUTF8 = utf8.count
            freshUTF8 = min(freshUTF8, shownUTF8)
            waitingSince = nil
            return text[...]
        }
        let start = Self.characterBoundary(in: text, atOrBefore: utf8.index(utf8.startIndex, offsetBy: shownUTF8))
        let waiting = waitingSince ?? now
        waitingSince = waiting

        let pending = text[start...]
        let end: String.Index?
        if !streaming {
            // Fertig: der Rest sofort als letztes Stück.
            end = text.endIndex
        } else if now - freshSince < Self.fadeDuration {
            end = nil
        } else if pending.count > 2 * Self.maxHoldCount {
            // Weit im Rückstand (etwa nach einem großen Schub): aufholen.
            end = Self.lastWordEnd(in: pending)
        } else if let sentence = Self.firstSentenceEnd(in: pending) {
            end = sentence
        } else if now - waiting >= Self.maxHold || pending.count >= Self.maxHoldCount {
            end = Self.lastWordEnd(in: pending)
        } else {
            end = nil
        }

        if let end, end > start {
            freshUTF8 = utf8.distance(from: utf8.startIndex, to: start)
            shownUTF8 = utf8.distance(from: utf8.startIndex, to: end)
            freshSince = now
            waitingSince = end < text.endIndex ? now : nil
            return text[..<end]
        }
        return text[..<start]
    }

    /// Das Ende des ersten vollständigen Satzes oder der ersten Zeile in
    /// `pending`, hinter dem Leerraum, der ihn abschließt. So ist kein Stück
    /// länger als ein Satz; mehrere fertige Sätze erscheinen nacheinander.
    static func firstSentenceEnd(in pending: Substring) -> String.Index? {
        var i = pending.startIndex
        while i < pending.endIndex {
            let c = pending[i]
            let next = pending.index(after: i)
            if c == "\n" || (next < pending.endIndex && ".!?:;…".contains(c)
                && pending[next].isWhitespace && !endsAbbreviation(pending[..<next])) {
                // Den Leerraum dahinter mitnehmen, auch Leerzeilen: Sie wären
                // sonst ein eigenes, unsichtbares Stück.
                var end = next
                while end < pending.endIndex, pending[end].isWhitespace { end = pending.index(after: end) }
                return end
            }
            i = next
        }
        return nil
    }

    /// Hinter dem letzten Leerraum in `pending`, oder nil, wenn das erste Wort
    /// noch nicht fertig ist: Ein Wort wird nie geteilt.
    static func lastWordEnd(in pending: Substring) -> String.Index? {
        guard let space = pending.lastIndex(where: \.isWhitespace) else { return nil }
        return pending.index(after: space)
    }

    /// Endet der Text mit einer Abkürzung oder Ordnungszahl statt einem
    /// Satz? "z.B.", "d.h.", "bzw.", "ca.", "3." (wie in "3. Dezember").
    static func endsAbbreviation(_ text: Substring) -> Bool {
        guard text.last == "." else { return false }
        let word = text.dropLast().reversed().prefix { !$0.isWhitespace && $0 != "(" }
        let token = String(word.reversed())
        if token.isEmpty { return false }
        if token.contains(".") { return true }                 // z.B, d.h, u.a
        if token.allSatisfy(\.isNumber) { return true }        // 3.
        if token.count == 1, token.first!.isLetter { return true }
        return abbreviations.contains(token.lowercased())
    }

    private static let abbreviations: Set<String> = [
        "bzw", "ca", "vgl", "ggf", "evtl", "inkl", "exkl", "zzgl", "nr", "dr", "prof", "hr", "fr",
        "mio", "mrd", "tel", "str", "abs", "bsp", "sog", "vs", "approx",
    ]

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
