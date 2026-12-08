import Foundation
import PiProto
import Testing
@testable import PiKit

@Suite struct BackgroundWatchTests {
    func info(_ instance: String, name: String = "", working: Bool = false,
              notice: (UInt64, Pirc_V1alpha1_NoticeKind, String)? = nil) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = instance
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.name = name
        a.working = working
        if let notice {
            a.notice.number = notice.0
            a.notice.kind = notice.1
            a.notice.text = notice.2
        }
        return SessionInfo(entry: e, announcement: a)
    }

    @Test func staysOnlyWhilePiWorks() {
        #expect(BackgroundWatch.worthStaying([info("a"), info("b", working: true)]))
        #expect(!BackgroundWatch.worthStaying([info("a")]))
        #expect(!BackgroundWatch.worthStaying([]))
    }

    @Test func reportsEachNewNoticeOnce() {
        var watch = BackgroundWatch(sessions: [info("a", name: "App", working: true, notice: (5, .finished, "alt"))])
        // Nichts Neues.
        #expect(watch.alerts(for: [info("a", name: "App", working: true, notice: (5, .finished, "alt"))]).isEmpty)
        // Turn fertig: eine Mitteilung mit pis Text.
        let done = [info("a", name: "App", notice: (6, .finished, "Alles erledigt."))]
        let alerts = watch.alerts(for: done)
        #expect(alerts.count == 1)
        #expect(alerts.first?.title == "App ist fertig")
        #expect(alerts.first?.body == "Alles erledigt.")
        // Dieselbe Notice nicht noch einmal.
        #expect(watch.alerts(for: done).isEmpty)
    }

    @Test func questionsAndErrorsAndEmptyText() {
        var watch = BackgroundWatch(sessions: [info("a", name: "App"), info("b", name: "Web")])
        let alerts = watch.alerts(for: [
            info("a", name: "App", notice: (1, .question, "")),
            info("b", name: "Web", notice: (2, .failed, "rate limit")),
        ])
        #expect(alerts.map(\.title) == ["App fragt", "Web: Fehler"])
        #expect(alerts.map(\.body) == ["pi wartet auf eine Antwort.", "rate limit"])
        // Antworten aus der Mitteilung nur nach einem Turn, nicht auf Fragen.
        #expect(alerts.map(\.replyable) == [false, true])
        #expect(Set(alerts.map(\.identifier)).count == 2)
    }

    @Test func sessionAppearingInBackgroundDoesNotReportItsOldNotice() {
        var watch = BackgroundWatch(sessions: [])
        #expect(watch.alerts(for: [info("neu", notice: (9, .finished, "alt"))]).isEmpty)
        #expect(watch.alerts(for: [info("neu", notice: (10, .finished, "neu"))]).count == 1)
    }
}
