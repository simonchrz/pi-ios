@testable import PiKit
import Testing

@Suite struct ExpansionTests {
    /// Aufgeklappt bleibt aufgeklappt, solange niemand zuklappt: Der
    /// Zustand hängt am Schlüssel, nicht an der View.
    @Test func aufUndZu() {
        var e = Expansion()
        let g = Expansion.Key.group("group-call_1")
        #expect(!e.isOpen(g))
        e.toggle(g)
        #expect(e.isOpen(g))
        e.set(g, open: true)
        #expect(e.isOpen(g))
        e.toggle(g)
        #expect(!e.isOpen(g))
        e.set(g, open: false)
        #expect(e.open.isEmpty)
    }

    /// Gruppe, Eintrag, Gedanke und Notiz mit derselben ID kommen sich
    /// nicht in die Quere; Gedanken einer Antwort zählen je Block.
    @Test func schlüsselGetrennt() {
        let id = "call_1"
        let keys = [Expansion.Key.item(id), Expansion.Key.group(id),
                    Expansion.Key.thinking(item: id, block: 0), Expansion.Key.thinking(item: id, block: 1),
                    Expansion.Key.note(item: id, "overflow")]
        #expect(Set(keys).count == keys.count)
        var e = Expansion()
        e.set(Expansion.Key.thinking(item: id, block: 1), open: true)
        #expect(!e.isOpen(Expansion.Key.thinking(item: id, block: 0)))
        #expect(!e.isOpen(Expansion.Key.item(id)))
    }
}
