import Foundation
#if canImport(ActivityKit)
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
}

#if canImport(ActivityKit)
/// Die Attribute einer Live Activity: was fest ist, solange die Activity
/// lebt (hier der Name der Session); der Inhaltszustand kommt per Push vom
/// Gateway. Geteilt zwischen der App, die die Activity startet, und der
/// Widget-Extension, die sie zeichnet.
@available(iOS 18.0, macOS 27.3, *)
public struct PiActivityAttributes: ActivityAttributes {
    public typealias ContentState = PiActivityContentState
    /// Der Name der Session, über dem Status zu zeigen.
    public var title: String
    public init(title: String) { self.title = title }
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
}

extension PiActivityContentState {
    /// Das Wort für den Inhalt; ein unbekannter Schreibwert zählt als
    /// „pi arbeitet“ — die Activity läuft ja.
    public var label: String { state?.label ?? PiActivityStatus.running.label }
    /// Das SF-Symbol für den Inhalt, wie `label` für Unbekanntes.
    public var symbol: String { state?.symbol ?? PiActivityStatus.running.symbol }
}