/// Das Zeichen vor einer Session in der Liste. Eine offene Frage geht vor:
/// Rückfragen aus einem Tool-Aufruf (etwa „Push – Erlauben?“) kommen, während
/// pi arbeitet, und hinter dem Spinner sähe man sie nicht.
public enum SessionListMark: Equatable, Sendable {
    /// pi wartet auf eine Antwort.
    case asking
    /// pi arbeitet oder kompaktiert.
    case busy
    /// Fertig oder fehlgeschlagen, seit Simon zuletzt reinsah.
    case unread
    case quiet

    public init(_ info: SessionInfo, unread: Bool) {
        if !info.questions.isEmpty {
            self = .asking
        } else if info.working || info.compacting {
            self = .busy
        } else if unread {
            self = .unread
        } else {
            self = .quiet
        }
    }
}
