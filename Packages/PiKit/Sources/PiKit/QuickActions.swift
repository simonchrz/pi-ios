import Foundation

/// Ein Kurzbefehl am App-Icon (lange drücken): eine der zuletzt aktiven
/// Sessions öffnen oder einen neuen Agent starten. Nur Daten; die App macht
/// daraus `UIApplicationShortcutItem`s und liest sie beim Antippen zurück.
public struct QuickAction: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case newAgent
        case session(String)
    }

    public static let newAgentType = "de.simonchrz.pi-ios.new-agent"
    public static let sessionType = "de.simonchrz.pi-ios.session"
    public static let sessionKey = "session"
    /// Mehr als vier zeigt iOS ohnehin nicht; einer bleibt für den neuen Agent.
    public static let maxSessions = 3

    public var target: Target
    public var title: String
    public var subtitle: String?

    public init(target: Target, title: String, subtitle: String? = nil) {
        self.target = target
        self.title = title
        self.subtitle = subtitle
    }

    public var type: String {
        switch target {
        case .newAgent: Self.newAgentType
        case .session: Self.sessionType
        }
    }

    public var userInfo: [String: String] {
        switch target {
        case .newAgent: [:]
        case .session(let id): [Self.sessionKey: id]
        }
    }

    /// Das Ziel eines angetippten Kurzbefehls; nil für fremde oder kaputte.
    public static func target(type: String, userInfo: [String: Any]?) -> Target? {
        switch type {
        case newAgentType:
            return .newAgent
        case sessionType:
            guard let id = userInfo?[sessionKey] as? String, !id.isEmpty else { return nil }
            return .session(id)
        default:
            return nil
        }
    }

    /// Die Kurzbefehle für diese Sessions (in der Reihenfolge der Liste, also
    /// arbeitende und zuletzt gestartete zuerst); den neuen Agent nur, wenn
    /// ein Rechner ihn starten kann. iOS zeigt den ersten am nächsten am Icon.
    public static func list(sessions: [SharedSession], canLaunch: Bool) -> [QuickAction] {
        var actions = sessions.prefix(maxSessions).map { s in
            QuickAction(target: .session(s.id), title: s.title, subtitle: s.subtitle.isEmpty ? nil : s.subtitle)
        }
        if canLaunch { actions.append(QuickAction(target: .newAgent, title: "Neuer Agent")) }
        return actions
    }
}
