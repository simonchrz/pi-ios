import Foundation
import Observation

/// Wo man in einem Chat liest: die oberste sichtbare Zeile und wie weit
/// ihre Oberkante über der sichtbaren Oberkante liegt (in Punkten). Mit dem
/// Abstand springt die Ansicht beim Zurückkehren nicht um eine halbe Zeile.
public struct ReadingSpot: Equatable, Sendable {
    public var rowID: String
    public var offset: Double

    public init(rowID: String, offset: Double) {
        self.rowID = rowID
        self.offset = offset
    }

    /// Wo eine Zeile im Inhalt liegt.
    public struct Span: Equatable, Sendable {
        public var minY: Double
        public var maxY: Double

        public init(minY: Double, maxY: Double) {
            self.minY = minY
            self.maxY = maxY
        }
    }

    /// Die Lesestelle an der sichtbaren Oberkante `visibleTop` (in
    /// Inhaltskoordinaten): die letzte Zeile, die an oder über ihr beginnt.
    /// Steht die Oberkante über allen (Kopfzeile „Ältere laden“), die erste.
    public static func at(visibleTop: Double, spans: [String: Span]) -> ReadingSpot? {
        let sorted = spans.sorted { $0.value.minY < $1.value.minY }
        guard let row = sorted.last(where: { $0.value.minY <= visibleTop + 0.5 }) ?? sorted.first else { return nil }
        return ReadingSpot(rowID: row.key, offset: visibleTop - row.value.minY)
    }

    /// Was als Nächstes zu tun ist, um zur Lesestelle zurückzukommen.
    public enum Step: Equatable, Sendable {
        /// Die sichtbare Oberkante dorthin (Inhaltskoordinaten).
        case scroll(to: Double)
        /// Die Lesestelle steht oben.
        case arrived
        /// Noch keine Höhe oder unbekannte Zeile oben: abwarten.
        case wait
        /// Die Zeile steht nicht mehr im Verlauf.
        case gone
    }

    /// Der nächste Schritt zurück zur Lesestelle. `topRow`: die oberste
    /// frisch gemessene Zeile; nil, solange keine gemessen ist (gleich nach
    /// dem Push-Übergang), dann gilt die letzte: Der Chat öffnet am Ende.
    /// `span`: die frisch gemessene Lage der gesuchten. Steht sie oben oder
    /// im Bild, genau hin. Sonst höchstens 80 % der sichtbaren Höhe in ihre
    /// Richtung (aus der Reihenfolge `order`), wie beim Scrollen mit dem
    /// Finger: So baut die LazyVStack eine Zeile an die nächste und misst
    /// sie. Springt man weiter (auch zu einer ID), schätzt sie dort neu und
    /// landet viele Zeilen daneben. Ist die Zeile noch weit weg, darf der
    /// Schritt größer sein (`stride`, siehe `Stride`): Überspringt er sie,
    /// kehrt sich die Richtung um, und der Schritt halbiert sich.
    public func nextStep(visibleTop top: Double, viewHeight: Double, topRow: String?, span: Span?,
                         order: [String], stride: Double? = nil) -> Step {
        guard let target = order.firstIndex(of: rowID) else { return .gone }
        let current = topRow.map { order.firstIndex(of: $0) } ?? order.indices.last
        guard viewHeight > 0, let current else { return .wait }
        let step = viewHeight * 0.8
        if let span, current == target || (span.minY >= top && span.minY < top + viewHeight) {
            let want = span.minY + offset
            guard abs(want - top) >= 1 else { return .arrived }
            return .scroll(to: want > top ? min(want, top + step) : max(want, top - step))
        }
        let far = max(stride ?? step, step)
        if target < current { return top > 0 ? .scroll(to: max(top - far, 0)) : .arrived }
        if target > current { return .scroll(to: top + far) }
        return .wait
    }
}

extension ReadingSpot {
    /// Wie weit ein Schritt geht, solange die Zeile nicht im Bild ist:
    /// anfangs mehrere Bildhöhen, nach jedem Richtungswechsel die Hälfte,
    /// nie unter 80 % der Bildhöhe. So ist auch eine Lesestelle ganz oben in
    /// einem langen Verlauf schnell erreicht, ohne hin und her zu pendeln.
    public struct Stride: Equatable, Sendable {
        public private(set) var length: Double?
        private var direction: Double = 0

        public init() {}

        /// Nach einem Schritt von `from` nach `to`, bei sichtbarer Höhe
        /// `viewHeight`.
        public mutating func stepped(from: Double, to: Double, viewHeight: Double) {
            let dir: Double = to < from ? -1 : 1
            let current = length ?? viewHeight * ReadingSpot.firstStride
            length = direction != 0 && dir != direction ? max(current / 2, viewHeight * 0.8) : current
            direction = dir
        }
    }

    /// Der erste weite Schritt, in Bildhöhen.
    public static let firstStride: Double = 4
}

/// Die Lesestellen der Sessions, solange die App läuft: Wer einen Chat
/// mitten im Verlauf verlässt, findet ihn beim Zurückkehren dort wieder.
@MainActor
@Observable
public final class ReadingSpots {
    private var spots: [String: ReadingSpot] = [:]

    public init() {}

    public subscript(session: String) -> ReadingSpot? {
        get { spots[session] }
        set { spots[session] = newValue }
    }
}
