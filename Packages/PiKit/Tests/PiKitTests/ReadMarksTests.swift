import Foundation
import PiProto
import Testing
@testable import PiKit

@MainActor
@Suite struct ReadMarksTests {
    private let start = Date(timeIntervalSince1970: 1_000)
    private var startMs: UInt64 { 1_000_000 }

    private func defaults() -> UserDefaults {
        let name = "ReadMarksTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func alteNoticesVomErstenStartGeltenAlsGelesen() {
        let marks = ReadMarks(now: start)
        #expect(!marks.isUnread("a", notice: startMs - 1))
        #expect(!marks.isUnread("a", notice: nil))
        #expect(marks.isUnread("a", notice: startMs + 1))
    }

    @Test func ansehenMarkiertBisZurAktuellenNotice() {
        let marks = ReadMarks(now: start)
        marks.markRead("a", notice: startMs + 5)
        #expect(!marks.isUnread("a", notice: startMs + 5))
        #expect(marks.isUnread("a", notice: startMs + 6))
        #expect(marks.isUnread("b", notice: startMs + 5))
    }

    @Test func überlebtNeustart() {
        let defaults = defaults()
        let marks = ReadMarks(defaults: defaults, now: start)
        marks.markRead("a", notice: startMs + 5)
        let again = ReadMarks(defaults: defaults, now: start.addingTimeInterval(3600))
        #expect(!again.isUnread("a", notice: startMs + 5))
        // Der erste Start bleibt die Grenze, nicht der zweite.
        #expect(again.isUnread("b", notice: startMs + 5))
    }

    /// Eine Session, wie die App sie aus dem Relay kennt.
    private func info(_ instance: String, notice: (UInt64, Pirc_V1alpha1_NoticeKind, String)? = nil) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = instance
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.name = instance
        if let notice {
            a.notice.number = notice.0
            a.notice.kind = notice.1
            a.notice.text = notice.2
        }
        return SessionInfo(entry: e, announcement: a)
    }

    @Test func zaehltUndMarkiertSessionsueberSeinInfo() {
        let marks = ReadMarks(now: start)
        let a = info("a", notice: (startMs + 5, .finished, "fertig"))
        let b = info("b", notice: (startMs + 6, .question, "Frage"))
        let c = info("c")
        #expect(marks.unreadCount([a, b, c]) == 2)
        marks.markRead(a)
        #expect(marks.unreadCount([a, b, c]) == 1)
        // Ohne Notice zaehlt nie.
        #expect(!marks.isUnread(c))
        marks.markRead(c)
        #expect(marks.unreadCount([a, b, c]) == 1)
    }

    @Test func markReadNurMitNeuererNotice() {
        let marks = ReadMarks(now: start)
        marks.markRead("a", notice: startMs + 9)
        // Aeltere oder leere Notice lassen den Merker in Ruhe.
        marks.markRead("a", notice: startMs + 8)
        #expect(marks.isUnread("a", notice: startMs + 10))
        marks.markRead("a", notice: nil)
        #expect(marks.isUnread("a", notice: startMs + 10))
    }

    @Test func vergisstDieAeltestenWennZuVielDaSind() {
        let marks = ReadMarks(now: start)
        for n in 1...ReadMarks.maxStored + 10 {
            marks.markRead("s\(n)", notice: startMs + UInt64(n))
        }
        // Die aeltesten zehn fielen weg und gelten wieder als ungelesen.
        #expect(marks.isUnread("s1", notice: startMs + 1))
        #expect(!marks.isUnread("s\(ReadMarks.maxStored)", notice: startMs + UInt64(ReadMarks.maxStored)))
        #expect(!marks.isUnread("s\(ReadMarks.maxStored + 10)", notice: startMs + UInt64(ReadMarks.maxStored + 10)))
    }
}
