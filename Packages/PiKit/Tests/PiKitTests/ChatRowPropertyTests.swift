import Foundation
import Testing
@testable import PiKit

/// `ChatRow.rows` mit tausenden erzeugten Verläufen: Regeln, die für jeden
/// Verlauf gelten müssen, statt einzelner Beispiele. Fängt Fehler wie den
/// doppelt angezeigten Eintrag oder den Fragebogen in der Tool-Gruppe, auch
/// in Kombinationen, an die kein Beispiel-Test denkt.
@Suite struct ChatRowPropertyTests {
    enum Kind: CaseIterable {
        case tool, openTool, questionnaire, openQuestionnaire, say, error, think, user, note
    }

    /// Ein Verlauf aus `count` Einträgen mit eindeutigen IDs.
    static func history(_ random: inout SeededRandom, count: Int) -> [ChatItem] {
        (0..<count).map { n in
            let kind = random.weighted([
                (Kind.tool, 30), (.openTool, 6), (.questionnaire, 4), (.openQuestionnaire, 3),
                (.say, 14), (.error, 3), (.think, 14), (.user, 8), (.note, 3),
            ])
            return item(kind, id: "i\(n)", at: Date(timeIntervalSince1970: Double(n)))
        }
    }

    static func item(_ kind: Kind, id: String, at: Date = .now) -> ChatItem {
        let done = ToolOutcome(text: "ok", isError: false, durationMs: 500)
        let questions = #"{"questions":[{"id":"a","prompt":"Welche?","options":[{"label":"x"}]}]}"#
        let content: ChatItem.Content = switch kind {
        case .tool: .tool(name: "bash", arguments: #"{"command":"ls"}"#, progress: nil, outcome: done)
        case .openTool: .tool(name: "bash", arguments: #"{"command":"make"}"#, progress: nil, outcome: nil)
        case .questionnaire: .tool(name: "questionnaire", arguments: questions, progress: nil,
                                   outcome: ToolOutcome(text: "a: user selected: 1. x", isError: false))
        case .openQuestionnaire: .tool(name: "ask_user_question", arguments: questions, progress: nil, outcome: nil)
        case .say: assistant(.text, error: nil)
        case .error: assistant(.text, error: "kaputt")
        case .think: assistant(.thinking, error: nil)
        case .user: .user(text: "los", images: [], attachments: [], requestID: nil)
        case .note: .notification(level: .info, text: "Hinweis")
        }
        return ChatItem(id: id, at: at, content: content)
    }

    private static func assistant(_ kind: ContentBlock.Kind, error: String?) -> ChatItem.Content {
        .assistant(blocks: [ContentBlock(kind: kind, text: "…")], streaming: false, stop: nil,
                   error: error, model: nil, usage: nil)
    }

    static func contents(of row: ChatRow) -> [ChatItem] {
        switch row {
        case .item(let item): [item]
        case .toolGroup(let items): items
        }
    }

    static func isQuestionnaire(_ item: ChatItem) -> Bool {
        if case .tool(let name, _, _, _) = item.content { QuestionnaireCall.isQuestionnaire(tool: name) } else { false }
    }

    static func isWork(_ item: ChatItem) -> Bool {
        if case .tool = item.content { !isQuestionnaire(item) } else { false }
    }

    static func isOpenWork(_ item: ChatItem) -> Bool {
        if case .tool(_, _, _, let outcome) = item.content { isWork(item) && outcome == nil } else { false }
    }

    static func isAnswerText(_ item: ChatItem) -> Bool {
        if case .assistant(let blocks, _, _, let error, _, _) = item.content {
            error == nil && blocks.contains { $0.kind == .text }
        } else { false }
    }

    static func hasError(_ item: ChatItem) -> Bool {
        if case .assistant(_, _, _, let error, _, _) = item.content { error != nil } else { false }
    }

    /// Alle Regeln für einen Verlauf; `seed` steht in jeder Meldung.
    static func check(_ items: [ChatItem], working: Bool, seed: UInt64) {
        let rows = ChatRow.rows(of: items, working: working)
        let context = Comment(rawValue: "seed \(seed), working \(working), \(items.count) Einträge")

        // Jeder Eintrag genau einmal, in der Reihenfolge des Verlaufs.
        #expect(rows.flatMap { Self.contents(of: $0) }.map { $0.id } == items.map { $0.id }, context)
        // Eindeutige Zeilen-IDs: doppelte IDs im ForEach zeigen Zeilen
        // doppelt oder gar nicht.
        #expect(Set(rows.map { $0.id }).count == rows.count, context)

        for row in rows {
            guard case .toolGroup(let group) = row else { continue }
            // Eine Gruppe hat mindestens zwei Arbeitsaufrufe ...
            #expect(group.filter { Self.isWork($0) }.count >= 2, context)
            // ... nie einen Fragebogen, keine User-Nachricht, keinen Fehler.
            #expect(!group.contains { Self.isQuestionnaire($0) }, context)
            #expect(!group.contains { $0.isUser }, context)
            #expect(!group.contains { Self.hasError($0) }, context)
        }

        // Die letzte Antwort verschwindet nie in einer Gruppe.
        if let last = items.last, isAnswerText(last) {
            #expect(rows.last == .item(last), context)
        }
        // Der laufende Aufruf steht als eigene, letzte Zeile.
        if working, let last = items.last, isOpenWork(last) {
            #expect(rows.last == .item(last), context)
        }
        // Die Suche findet jeden Eintrag in der Zeile, in der er steht.
        for row in rows {
            for item in contents(of: row) {
                #expect(ChatRow.rowID(for: item.id, in: items, working: working) == row.id, context)
            }
        }
        // Was vor der letzten User-Nachricht liegt, ändert sich nicht mehr,
        // egal was danach kommt und ob pi gerade arbeitet: SwiftUI muss
        // frühere Turns nicht neu aufbauen.
        if let u = items.lastIndex(where: \.isUser) {
            let before = ChatRow.rows(of: Array(items[..<u]), working: false)
            #expect(Array(rows.prefix(before.count)) == before, context)
        }
    }

    @Test(arguments: 0..<20)
    func regelnGeltenFürErzeugteVerläufe(batch: Int) {
        for n in 0..<100 {
            let seed = UInt64(batch * 100 + n)
            var random = SeededRandom(seed: seed)
            let count = Int.random(in: 0...40, using: &random)
            let items = Self.history(&random, count: count)
            Self.check(items, working: false, seed: seed)
            Self.check(items, working: true, seed: seed)
        }
    }

    /// Wachsender Verlauf wie beim Streaming: Jeder Zwischenstand erfüllt
    /// die Regeln.
    @Test func jederZwischenstandErfülltDieRegeln() {
        for seed in UInt64(5000)..<5050 {
            var random = SeededRandom(seed: seed)
            let items = Self.history(&random, count: 30)
            for end in 0...items.count {
                Self.check(Array(items[..<end]), working: true, seed: seed)
            }
        }
    }

    /// Ein offener Aufruf ohne Ergebnis weiter oben (abgebrochen) bleibt in
    /// seiner Gruppe, auch während pi am nächsten Turn arbeitet.
    @Test func offenerAufrufWeiterObenBleibtInDerGruppe() {
        let items = [Self.item(.user, id: "u1"), Self.item(.tool, id: "t1"), Self.item(.tool, id: "t2"),
                     Self.item(.openTool, id: "t3"), Self.item(.user, id: "u2"), Self.item(.openTool, id: "t4")]
        #expect(ChatRow.rows(of: items, working: true).map(\.id) == ["u1", "group-t1", "u2", "t4"])
    }
}
