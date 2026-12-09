import Foundation
import PiProto
import Testing
@testable import PiKit

@Suite struct SessionListMarkTests {
    func info(working: Bool = false, compacting: Bool = false, asking: Bool = false) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = "i"
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.working = working
        a.compacting = compacting
        if asking {
            var q = Pirc_V1alpha1_Question()
            q.id = "q"
            q.kind = .confirm
            q.title = "Push"
            q.message = "Erlauben?\n\ngit push"
            q.answerable = true
            a.questions = [q]
        }
        return SessionInfo(entry: e, announcement: a)
    }

    /// Der Fall vom 09.12.: Die Push-Rückfrage kommt aus dem laufenden
    /// bash-Aufruf, pi arbeitet also noch.
    @Test func frageGehtVorArbeit() {
        #expect(SessionListMark(info(working: true, asking: true), unread: false) == .asking)
        #expect(SessionListMark(info(compacting: true, asking: true), unread: true) == .asking)
    }

    @Test func frageOhneArbeit() {
        #expect(SessionListMark(info(asking: true), unread: true) == .asking)
    }

    @Test func arbeitGehtVorUngelesen() {
        #expect(SessionListMark(info(working: true), unread: true) == .busy)
        #expect(SessionListMark(info(compacting: true), unread: false) == .busy)
    }

    @Test func ungelesenUndRuhig() {
        #expect(SessionListMark(info(), unread: true) == .unread)
        #expect(SessionListMark(info(), unread: false) == .quiet)
    }

    /// Die Rückfrage selbst kommt als Bestätigung samt Text in der App an.
    @Test func rückfrageAlsBestätigung() throws {
        let q = try #require(info(working: true, asking: true).questions.first)
        #expect(q.kind == .confirm)
        #expect(q.title == "Push")
        #expect(q.message.contains("git push"))
        #expect(q.answerable)
    }
}
