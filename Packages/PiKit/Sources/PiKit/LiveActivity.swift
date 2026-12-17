import Foundation
// ActivityKit gibt es nur auf iOS; auf macOS (swift test, CI) bleibt nur
// der Inhaltszustand, die Attribute fallen weg.
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

// MARK: - Live Activity (Sperrbildschirm und Dynamic Island)

/// Der Zustand einer Live Activity. Vertrag zwischen der App und der
/// pirc-Extension: die Extension schickt diese Schreibwerte per
/// ActivityUpdate, das Gateway stößt sie ans Widget. Unbekannte Werte
/// überstehen als Rohtext, damit eine neuere Extension die Ansicht nicht
/// bricht.
public enum PiActivityStatus: String, Codable, Sendable {
    /// Die App startet die Activity zu Beginn eines Turns.
    case running = "running"
    /// Der Turn ist fertig.
    case finished = "finished"
    /// Der Turn endete mit einem Fehler.
    case failed = "failed"
    /// pi stellt eine Frage und wartet auf die Antwort.
    case question = "question"
}

/// Der Inhaltszustand einer Live Activity: ein Status und eine kurze Zeile
/// Detail (der Meldungstext, höchstens 512 Bytes von der Extension). Ein
/// einfacher Typ ohne ActivityKit-Bezug, damit er auch ohne das Framework
/// testbar bleibt; `PiActivityAttributes` nimmt ihn als ContentState.
public struct PiActivityContentState: Codable, Hashable, Sendable {
    /// Der Status als Schreibwert, siehe `PiActivityStatus`.
    public var status: String
    /// Eine kurze Zeile über den Zustand, etwa der Meldungstext; darf leer
    /// sein.
    public var detail: String

    public init(status: String, detail: String = "") {
        self.status = status
        self.detail = detail
    }

    public init(status: PiActivityStatus, detail: String = "") {
        self.status = status.rawValue
        self.detail = detail
    }

    /// Der Status als bekannter Fall; nil für einen unbekannten Schreibwert.
    public var state: PiActivityStatus? { PiActivityStatus(rawValue: status) }

    private enum CodingKeys: String, CodingKey { case status, detail }

    /// Nachsichtig: Fehlt ein Feld im Push (ein älteres Relay schickte zum
    /// Ende `{}`), gilt „running“ bzw. leer, statt dass das System den Push
    /// verwirft, weil er sich nicht dekodieren lässt.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? PiActivityStatus.running.rawValue
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

#if canImport(ActivityKit) && os(iOS)
/// Die Attribute einer Live Activity: was fest ist, solange die Activity
/// lebt (hier der Name der Session); der Inhaltszustand kommt per Push vom
/// Gateway. Geteilt zwischen der App, die die Activity startet, und der
/// Widget-Extension, die sie zeichnet.
@available(iOS 18.0, *)
public struct PiActivityAttributes: ActivityAttributes {
    public typealias ContentState = PiActivityContentState
    /// Der Name der Session, über dem Status zu zeigen.
    public var title: String
    /// Die Session, zu der diese Activity gehört — damit die App nach
    /// einem Neustart ihre eigene Activity wiederfindet
    /// (`Activity.activities`) statt eine zweite zu starten.
    public var sessionID: String
    public init(title: String, sessionID: String) {
        self.title = title
        self.sessionID = sessionID
    }
}
#endif

// MARK: - Darstellung (testbar, damit die Widget-View dünn bleibt)

extension PiActivityStatus {
    /// Das Wort für den Zustand, kurz genug für die Dynamic Island.
    public var label: String {
        switch self {
        case .running: "pi arbeitet"
        case .finished: "Fertig"
        case .failed: "Fehlgeschlagen"
        case .question: "Fragt"
        }
    }

    /// Der Name eines SF-Symbols für den Zustand; die Widget-Extension
    /// macht daraus ein Image. Als String, damit PiKit ohne SwiftUI bleibt.
    public var symbol: String {
        switch self {
        case .running: "hourglass"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .question: "questionmark.circle.fill"
        }
    }

    /// Ein sehr kurzes Wort für die Compact-Anzeige der Dynamic Island,
    /// wo neben dem Symbol nur Platz für ein paar Buchstaben ist.
    public var compactLabel: String {
        switch self {
        case .running: "läuft"
        case .finished: "fertig"
        case .failed: "Fehler"
        case .question: "frage"
        }
    }
}

extension PiActivityContentState {
    /// Das Wort für den Inhalt; ein unbekannter Schreibwert zählt als
    /// „pi arbeitet“ — die Activity läuft ja.
    public var label: String { state?.label ?? PiActivityStatus.running.label }
    /// Das SF-Symbol für den Inhalt, wie `label` für Unbekanntes.
    public var symbol: String { state?.symbol ?? PiActivityStatus.running.symbol }
    /// Das kurze Wort für die Compact-Insel, wie `label` für Unbekanntes.
    public var compactLabel: String { state?.compactLabel ?? PiActivityStatus.running.compactLabel }
}

// MARK: - Lebensdauer-Regeln

/// Was mit der Sessionliste geschehen soll: welche Sessions eine Live
/// Activity bekommen sollen und welche keine mehr haben sollen.
public struct ActivityPlan: Equatable, Sendable {
    /// Sessions, für die eine Activity starten soll.
    public var start: [String]
    /// Sessions, deren Activity enden soll.
    public var end: [String]

    public init(start: [String] = [], end: [String] = []) {
        self.start = start
        self.end = end
    }
}

/// Wann eine Session eine Live Activity bekommt — reine Ableitung aus der
/// Sessionliste, damit die Regeln ohne ActivityKit testbar sind.
public enum ActivityPolicy {
    /// Eine Session, die arbeitet und noch keine Activity hat, bekommt
    /// eine; eine laufende behält sie. Hört pi auf zu arbeiten, zeigt die
    /// Activity den letzten geschobenen Stand (finished, failed, question
    /// kommt per Push vom Host) — bis Simon diese Meldung in der App
    /// gesehen hat oder die Session weg ist.
    ///
    /// Gesehen heißt: Die Session arbeitet nicht, ihre Notice ist neuer
    /// als `baseline` (die Notice beim Start der Activity) und `seen` sagt
    /// ja (ReadMarks). Die Grenze braucht es, weil `working` vor der neuen
    /// Ankündigung kommt: Kurz steht noch die alte, längst gelesene Notice
    /// da, und die Activity verschwände, bevor „Fertig“ ankommt.
    ///
    /// `dismissed` sind Sessions, deren Activity der Nutzer im laufenden
    /// Turn weggewischt hat: sie bekommen erst im nächsten Turn wieder eine
    /// (siehe `stillDismissed`).
    ///
    /// `enabled` ist der Schalter aus den Einstellungen: ist er aus, startet
    /// keine neue Activity und alle laufenden ended sie — abgeschaltet wird
    /// in der App, nicht im System.
    public static func plan(infos: [SessionInfo], active: Set<String>,
                            dismissed: Set<String> = [], enabled: Bool = true,
                            baseline: [String: UInt64] = [:],
                            seen: (SessionInfo) -> Bool = { _ in false }) -> ActivityPlan {
        guard enabled else {
            return ActivityPlan(start: [], end: active.sorted())
        }
        let present = Set(infos.map(\.id))
        let start = infos.filter { $0.working && !active.contains($0.id) && !dismissed.contains($0.id) }
            .map(\.id).sorted()
        let read = infos.filter {
            active.contains($0.id) && seenSince(baseline[$0.id], info: $0, seen: seen)
        }.map(\.id)
        let end = active.subtracting(present).union(read).sorted()
        return ActivityPlan(start: start, end: end)
    }

    /// Ob die Meldung, die die Activity gerade zeigt, schon gesehen ist:
    /// pi arbeitet nicht, die Notice kam nach `baseline` und ist gelesen.
    /// Ohne Notice nach dem Start bleibt die Activity, wie bisher.
    public static func seenSince(_ baseline: UInt64?, info: SessionInfo,
                                 seen: (SessionInfo) -> Bool) -> Bool {
        guard !info.working, let notice = info.notice, notice.number > (baseline ?? 0) else { return false }
        return seen(info)
    }

    /// Welche weggewischten Sessions weiter ruhen: nur die, die noch
    /// arbeiten. Ist der Turn vorbei (oder die Session weg), darf der
    /// nächste Turn wieder eine Activity starten.
    public static func stillDismissed(_ dismissed: Set<String>, infos: [SessionInfo]) -> Set<String> {
        let working = Set(infos.filter(\.working).map(\.id))
        return dismissed.intersection(working)
    }
}
