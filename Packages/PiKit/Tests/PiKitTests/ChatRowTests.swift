import Foundation
import Testing
@testable import PiKit

@Suite struct ChatRowTests {
    private func tool(_ id: String, done: Bool = true) -> ChatItem {
        ChatItem(id: id, content: .tool(name: "bash", arguments: "{}", progress: nil,
                                        outcome: done ? ToolOutcome(text: "ok", isError: false) : nil))
    }

    private func say(_ id: String, _ text: String = "Ich schaue nach.", error: String? = nil) -> ChatItem {
        ChatItem(id: id, content: .assistant(blocks: [ContentBlock(kind: .text, text: text)], streaming: false,
                                             stop: nil, error: error, model: nil, usage: nil))
    }

    private func think(_ id: String) -> ChatItem {
        ChatItem(id: id, content: .assistant(blocks: [ContentBlock(kind: .thinking, text: "hm")], streaming: false,
                                             stop: nil, error: nil, model: nil, usage: nil))
    }

    private func user(_ id: String) -> ChatItem {
        ChatItem(id: id, content: .user(text: "los", images: [], attachments: [], requestID: nil))
    }

    private func questionnaire(_ id: String, done: Bool = true) -> ChatItem {
        ChatItem(id: id, content: .tool(name: "questionnaire", arguments: #"{"questions":[]}"#, progress: nil,
                                        outcome: done ? ToolOutcome(text: "Q1: user wrote: x", isError: false) : nil))
    }

    @Test func fragebogenStehtImmerAllein() {
        // Mitten in der Arbeit: trennt die Gruppe, statt hineinzurutschen.
        let items = [user("u"), tool("t1"), tool("t2"), questionnaire("q"), tool("t3"), tool("t4"), say("a")]
        #expect(ChatRow.rows(of: items, working: false).map(\.id) == ["u", "group-t1", "q", "group-t3", "a"])
        // Erzähltext vor dem Fragebogen bleibt sichtbar (folgt kein Tool der Gruppe).
        let told = [user("u"), tool("t1"), tool("t2"), say("s"), questionnaire("q")]
        #expect(ChatRow.rows(of: told, working: false).map(\.id) == ["u", "group-t1", "s", "q"])
    }

    @Test func laufenderFragebogenNachGruppe() {
        let items = [user("u"), tool("t1"), tool("t2"), questionnaire("q", done: false)]
        #expect(ChatRow.rows(of: items, working: true).map(\.id) == ["u", "group-t1", "q"])
    }

    @Test func zweiFertigeAufrufeWerdenEineGruppe() {
        let items = [user("u"), tool("t1"), tool("t2"), say("a")]
        #expect(ChatRow.rows(of: items, working: false).map(\.id) == ["u", "group-t1", "a"])
    }

    @Test func einzelnerAufrufBleibtZeile() {
        let items = [user("u"), tool("t1"), say("a")]
        #expect(ChatRow.rows(of: items, working: false).map(\.id) == ["u", "t1", "a"])
    }

    @Test func laufenderAufrufStehtEinmalHinterDerGruppe() {
        // Früher kam die Gruppe doppelt heraus (gleiche ID zweimal im ForEach).
        let items = [user("u"), tool("t1"), tool("t2"), tool("t3", done: false)]
        let rows = ChatRow.rows(of: items, working: true)
        #expect(rows == [.item(items[0]), .toolGroup([items[1], items[2]]), .item(items[3])])
    }

    @Test func laufenderAufrufNachEinemFertigenBehältDieReihenfolge() {
        let items = [user("u"), tool("t1"), tool("t2", done: false)]
        #expect(ChatRow.rows(of: items, working: true).map(\.id) == ["u", "t1", "t2"])
    }

    @Test func ohneArbeitZähltDerOffeneAufrufZurGruppe() {
        let items = [user("u"), tool("t1"), tool("t2", done: false)]
        #expect(ChatRow.rows(of: items, working: false).map(\.id) == ["u", "group-t1"])
    }

    @Test func erzähltextZwischenAufrufenGehörtZurGruppe() {
        let items = [user("u"), tool("t1"), say("a1"), think("th"), tool("t2"), say("a2", "Fertig.")]
        let rows = ChatRow.rows(of: items, working: false)
        #expect(rows == [.item(items[0]), .toolGroup(Array(items[1...4])), .item(items[5])])
    }

    @Test func fehlerBleibtSichtbarAuchZwischenAufrufen() {
        let items = [user("u"), tool("t1"), say("a1", error: "kaputt"), tool("t2")]
        #expect(ChatRow.rows(of: items, working: false).map(\.id) == ["u", "t1", "a1", "t2"])
    }

    @Test func zeilenIDFindetEintragInDerGruppe() {
        let items = [user("u"), tool("t1"), say("a1"), tool("t2"), say("a2")]
        #expect(ChatRow.rowID(for: "a1", in: items, working: false) == "group-t1")
        #expect(ChatRow.rowID(for: "a2", in: items, working: false) == "a2")
        #expect(ChatRow.rowID(for: "fehlt", in: items, working: false) == nil)
    }

    private func thinking(_ id: String) -> ChatItem {
        ChatItem(id: id, content: .assistant(blocks: [ContentBlock(kind: .thinking, text: "hm")], streaming: true,
                                             stop: nil, error: nil, model: nil, usage: nil))
    }

    private func activity(_ items: [ChatItem], working: Bool = true, compacting: Bool = false) -> ChatRow.Activity? {
        ChatRow.activity(of: ChatRow.rows(of: items, working: working), working: working, compacting: compacting)
    }

    /// Der Fall vom Screenshot: Der letzte Aufruf ist fertig und in die
    /// Gruppe gerutscht, der nächste Gedanke entsteht zugeklappt darin.
    /// Unten muss trotzdem eine Arbeitszeile stehen.
    @Test func gedankeInDerGruppeZeigtArbeitszeile() {
        let items = [user("u"), tool("t1"), tool("t2"), tool("t3"), thinking("k")]
        #expect(ChatRow.rows(of: items, working: true).map(\.id) == ["u", "group-t1"])
        #expect(activity(items) == .thinking)
    }

    @Test func fertigerAufrufInDerGruppeZeigtArbeitszeile() {
        #expect(activity([user("u"), tool("t1"), tool("t2")]) == .working)
    }

    @Test func sichtbarStreamendeZeileBrauchtKeineArbeitszeile() {
        // Laufender Aufruf hinter der Gruppe.
        #expect(activity([user("u"), tool("t1"), tool("t2"), tool("t3", done: false)]) == nil)
        // Gedanke als eigene Zeile direkt nach dem Prompt.
        #expect(activity([user("u"), thinking("k")]) == nil)
        // Kompaktieren ändert daran nichts.
        #expect(activity([user("u"), tool("t1", done: false)], compacting: true) == nil)
    }

    @Test func arbeitszeileNurWährendDerArbeit() {
        #expect(activity([user("u"), tool("t1"), tool("t2")], working: false) == nil)
        #expect(activity([user("u")]) == .working)
        #expect(activity([user("u")], compacting: true) == .compacting)
        #expect(activity([]) == .working)
    }

    // MARK: - Sheet einer Tool-Gruppe

    @Test func sheetZeigtDieGruppe() {
        let items = [user("u"), tool("t1"), think("d"), tool("t2"), say("a")]
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: items, working: false)?.map(\.id) == ["t1", "d", "t2"])
    }

    @Test func sheetNimmtDenLaufendenAufrufMit() {
        // Der laufende Aufruf steht im Verlauf als eigene Zeile hinter der
        // Gruppe; im Sheet gehört er dazu.
        let items = [user("u"), tool("t1"), tool("t2"), tool("t3", done: false)]
        #expect(ChatRow.rows(of: items, working: true).map(\.id) == ["u", "group-t1", "t3"])
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: items, working: true)?.map(\.id) == ["t1", "t2", "t3"])
    }

    @Test func sheetBleibtBeimWachsenDieselbeGruppe() {
        var items = [user("u"), tool("t1"), tool("t2"), tool("t3", done: false)]
        items[3] = tool("t3")
        items.append(tool("t4", done: false))
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: items, working: true)?.map(\.id) == ["t1", "t2", "t3", "t4"])
    }

    @Test func sheetOhneFremdeZeilen() {
        // Ein laufender Aufruf hinter einer anderen Zeile gehört nicht dazu
        // (ein Fehler beendet die Gruppe), ebenso wenig ein offener
        // Fragebogen direkt hinter der Gruppe.
        let a = [user("u"), tool("t1"), tool("t2"), say("a", error: "kaputt"), tool("t3", done: false)]
        #expect(ChatRow.rows(of: a, working: true).map(\.id) == ["u", "group-t1", "a", "t3"])
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: a, working: true)?.map(\.id) == ["t1", "t2"])
        let b = [user("u"), tool("t1"), tool("t2"), questionnaire("q", done: false)]
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: b, working: true)?.map(\.id) == ["t1", "t2"])
    }

    @Test func sheetOhneGruppeIstNil() {
        let items = [user("u"), tool("t1"), say("a")]
        #expect(ChatRow.sheetItems(groupID: "group-t1", in: items, working: false) == nil)
        #expect(ChatRow.sheetItems(groupID: "u", in: items, working: false) == nil)
    }
}
