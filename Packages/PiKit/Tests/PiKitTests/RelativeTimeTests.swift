import Foundation
import Testing

@testable import PiKit

@Suite struct RelativeTimeTests {
    private func ago(_ seconds: Double) -> Date {
        Date().addingTimeInterval(-seconds)
    }

    @Test func ebenHeuteIstJetzt() {
        #expect(RelativeTime.text(ago(0)) == "jetzt")
    }

    @Test func gesternWirdAlsGesternZeigt() {
        #expect(RelativeTime.text(ago(86_400)) == "gestern")
    }

    @Test func vorEinigenTagenNenntDieTage() {
        #expect(RelativeTime.text(ago(3 * 86_400)) == "vor 3 Tagen")
    }

    @Test func deutscheSchreibweiseUnabhaengigVomSystemLocale() {
        // „vor 3 Tagen“, nicht „3 days ago“ — das Locale ist im Stil
        // festgesetzt, der System-Locale ändert nichts.
        let text = RelativeTime.text(ago(5 * 86_400))
        #expect(text.hasPrefix("vor "))
        #expect(text.hasSuffix("Tagen"))
    }
}
