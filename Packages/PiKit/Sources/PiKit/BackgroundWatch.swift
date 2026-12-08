import Foundation

/// Was die App tut, wenn sie in den Hintergrund geht, während pi arbeitet:
/// Die Verbindung bleibt kurz offen, und was pi in der Zeit meldet (Turn
/// fertig, Fehler, Frage), wird eine lokale Mitteilung. Die Logik ohne UIKit.
public struct BackgroundWatch: Sendable {
    /// Eine Mitteilung für eine neue Notice einer Session.
    public struct Alert: Equatable, Sendable {
        public var sessionID: String
        /// Eindeutig je Notice: dieselbe Notice wird nie zweimal gemeldet.
        public var identifier: String
        public var title: String
        public var body: String
        /// Ob man aus der Mitteilung antworten kann: nach einem Turn ja; eine
        /// Frage beantwortet man in der App.
        public var replyable: Bool

        public init(sessionID: String, identifier: String, title: String, body: String, replyable: Bool) {
            self.sessionID = sessionID
            self.identifier = identifier
            self.title = title
            self.body = body
            self.replyable = replyable
        }
    }

    /// Die zuletzt gesehene Notice-Nummer je Session.
    private var seen: [String: UInt64]

    /// Merkt sich, was beim Wechsel in den Hintergrund schon da war.
    public init(sessions: [SessionInfo]) {
        seen = Dictionary(sessions.map { ($0.id, $0.notice?.number ?? 0) }, uniquingKeysWith: max)
    }

    /// Ob es sich lohnt, verbunden zu bleiben: pi arbeitet noch irgendwo.
    public static func worthStaying(_ sessions: [SessionInfo]) -> Bool {
        sessions.contains(where: \.working)
    }

    /// Die Notices, die seit dem letzten Aufruf dazukamen, als Mitteilungen.
    /// Eine Session, die erst im Hintergrund auftaucht, meldet ihre alte
    /// Notice nicht.
    public mutating func alerts(for sessions: [SessionInfo]) -> [Alert] {
        var out: [Alert] = []
        for s in sessions {
            let number = s.notice?.number ?? 0
            guard let before = seen[s.id] else {
                seen[s.id] = number
                continue
            }
            guard let notice = s.notice, number > before else { continue }
            seen[s.id] = number
            out.append(Self.alert(notice, in: s))
        }
        return out
    }

    static func alert(_ notice: SessionNotice, in s: SessionInfo) -> Alert {
        let title: String
        let fallback: String
        switch notice.kind {
        case .finished:
            title = "\(s.title) ist fertig"
            fallback = "pi hat den Turn beendet."
        case .failed:
            title = "\(s.title): Fehler"
            fallback = "Der Turn endete mit einem Fehler."
        case .question:
            title = "\(s.title) fragt"
            fallback = "pi wartet auf eine Antwort."
        }
        return Alert(sessionID: s.id, identifier: "\(s.id)-\(notice.number)", title: title,
                     body: notice.text.isEmpty ? fallback : notice.text, replyable: notice.kind != .question)
    }
}
