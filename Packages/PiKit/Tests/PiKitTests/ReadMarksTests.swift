import Foundation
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
}
