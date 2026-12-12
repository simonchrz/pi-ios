import Testing
@testable import PiKit

/// Lange Nachrichten im Verlauf: ab welcher Länge zugeklappt, und was
/// zugeklappt shown wird.
@Suite struct MessageCollapseTests {
    @Test func kurzeNachrichtBleibtGanz() {
        #expect(!MessageCollapse.isCollapseable("kurz"))
        #expect(MessageCollapse.shown("kurz", expanded: false) == "kurz")
    }

    @Test func grenzeIstExklusiv() {
        let genau = String(repeating: "x", count: MessageCollapse.collapseLength)
        #expect(!MessageCollapse.isCollapseable(genau))
        #expect(MessageCollapse.isCollapseable(genau + "x"))
    }

    @Test func aufgeklapptZeigtAlles() {
        let lang = String(repeating: "x", count: MessageCollapse.collapseLength + 100)
        #expect(MessageCollapse.shown(lang, expanded: true) == lang)
    }

    @Test func zugeklapptZeigtDieErstenVierZeilen() {
        let text = (1..<60).map { "Zeile \($0) mit etwas mehr Text" }.joined(separator: "\n")
        let shown = MessageCollapse.shown(text, expanded: false)
        #expect(shown == "Zeile 1 mit etwas mehr Text\nZeile 2 mit etwas mehr Text\n"
                    + "Zeile 3 mit etwas mehr Text\nZeile 4 mit etwas mehr Text\n…")
    }

    @Test func langeZeileOhneUmbruecheBleibtVollstaendig() {
        // Über der Schwelle, aber unter vier Zeilen: nichts kürzbar, also
        // kein „…“-Anhängsel.
        let text = String(repeating: "x", count: MessageCollapse.collapseLength + 100)
        #expect(MessageCollapse.shown(text, expanded: false) == text)
    }
}
