import Foundation
import PiProto
import Testing
@testable import PiKit

private func item(_ entry: String = "", turn: String = "t1", _ body: Pirc_V1alpha1_ConversationItem.OneOf_Body) -> Pirc_V1alpha1_ConversationItem {
    var it = Pirc_V1alpha1_ConversationItem()
    it.entryID = entry
    it.turnID = turn
    it.body = body
    return it
}

private func user(_ text: String, request: String = "") -> Pirc_V1alpha1_ConversationItem.OneOf_Body {
    var m = Pirc_V1alpha1_UserMessage()
    m.text = text
    m.requestID = request
    return .userMessage(m)
}

private func delta(_ id: String, block: UInt32 = 0, text: String? = nil, thinking: String? = nil) -> Pirc_V1alpha1_AssistantDelta {
    var d = Pirc_V1alpha1_AssistantDelta()
    d.messageID = id
    d.turnID = "t1"
    d.blockIndex = block
    if let text { d.body = .text(text) }
    if let thinking { d.body = .thinking(thinking) }
    return d
}

@Suite struct ChatTests {
    @Test func pendingPromptIsReplacedByPisCopy() {
        var chat = Chat()
        chat.addPending(text: "hallo", requestID: "r1")
        #expect(chat.items.map(\.id) == ["r-r1"])
        chat.apply(item("e1", user("hallo", request: "r1")))
        #expect(chat.items.map(\.id) == ["e-e1"])
        #expect(chat.items[0].entryID == "e1")
    }

    @Test func deltasBuildStreamingMessageUntilFinal() {
        var chat = Chat()
        chat.apply(delta: delta("m1", thinking: "hm"), at: Date())
        chat.apply(delta: delta("m1", block: 1, text: "Hal"), at: Date())
        chat.apply(delta: delta("m1", block: 1, text: "lo"), at: Date())
        guard case .assistant(let blocks, let streaming, _, _, _, _) = chat.items[0].content else {
            Issue.record("kein assistant"); return
        }
        #expect(streaming)
        #expect(blocks == [ContentBlock(kind: .thinking, text: "hm"), ContentBlock(kind: .text, text: "Hallo")])

        var final = Pirc_V1alpha1_AssistantMessage()
        final.messageID = "m1"
        var b = Pirc_V1alpha1_ContentBlock()
        b.body = .text("Hallo!")
        final.content = [b]
        final.stopReason = .init(rawValue: 1)!
        chat.apply(item("e2", .assistantMessage(final)))
        // Ein spätes Delta ändert die fertige Nachricht nicht mehr.
        chat.apply(delta: delta("m1", text: "x"), at: Date())
        #expect(chat.items.count == 1)
        guard case .assistant(let done, let stillStreaming, let stop, _, _, _) = chat.items[0].content else {
            Issue.record("kein assistant"); return
        }
        #expect(!stillStreaming)
        #expect(stop == .stop)
        #expect(done == [ContentBlock(kind: .text, text: "Hallo!")])
    }

    @Test func laufenderWarteAufrufWirdErkannt() {
        var chat = Chat()
        #expect(chat.runningWait == nil)
        var call = Pirc_V1alpha1_ToolCall()
        call.toolCallID = "c1"
        call.toolName = "bash"
        call.argumentsJson = #"{"command":"gh pr checks 890 --watch"}"#
        chat.apply(item("e1", .toolCall(call)))
        #expect(chat.runningWait == WaitActivity(kind: .ci, pr: 890))
        // Ein Stück Antwort danach ändert nichts am laufenden Aufruf.
        chat.apply(delta: delta("m1", text: "warte"), at: Date())
        #expect(chat.runningWait?.pr == 890)

        var result = Pirc_V1alpha1_ToolResult()
        result.toolCallID = "c1"
        result.text = "ok"
        chat.apply(item("e2", .toolResult(result)))
        #expect(chat.runningWait == nil)
    }

    @Test func toolResultJoinsItsCall() {
        var chat = Chat()
        var call = Pirc_V1alpha1_ToolCall()
        call.toolCallID = "c1"
        call.toolName = "bash"
        call.argumentsJson = #"{"command":"ls"}"#
        chat.apply(item("e3", .toolCall(call)))
        var progress = Pirc_V1alpha1_ToolProgress()
        progress.toolCallID = "c1"
        progress.text = "a\nb"
        chat.apply(progress: progress)
        if case .tool(_, _, let p, _) = chat.items[0].content { #expect(p == "a\nb") }

        var result = Pirc_V1alpha1_ToolResult()
        result.toolCallID = "c1"
        result.text = "a\nb\nc"
        result.exitCode = 0
        chat.apply(item("e4", .toolResult(result)))
        #expect(chat.items.count == 1)
        guard case .tool(let name, _, let p2, let outcome) = chat.items[0].content else {
            Issue.record("kein tool"); return
        }
        #expect(name == "bash")
        #expect(p2 == nil)
        #expect(outcome?.text == "a\nb\nc")
        #expect(outcome?.exitCode == 0)
        #expect(outcome?.durationMs == nil)
    }

    @Test func historyFromEntryKeepsEarlierItems() {
        var chat = Chat()
        chat.apply(item("e1", user("eins")))
        chat.apply(item("e2", user("zwei")))
        chat.addPending(text: "drei", requestID: "r3")

        var h = Pirc_V1alpha1_History()
        h.fromEntry = true
        h.items = [item("e3", user("drei", request: "r3"))]
        chat.apply(history: h, after: "e2")
        #expect(chat.items.map(\.id) == ["e-e1", "e-e2", "e-e3"])
        #expect(!chat.loading)

        // Ohne from_entry ersetzt die History den Chat.
        var full = Pirc_V1alpha1_History()
        full.items = [item("e9", user("neu"))]
        full.truncated = true
        chat.apply(history: full, after: "e3")
        #expect(chat.items.map(\.id) == ["e-e9"])
        #expect(chat.truncated)
    }

    @Test func keepsAtMostLimitItems() {
        var chat = Chat()
        for i in 0..<(Chat.limit + 5) { chat.apply(item("e\(i)", user("\(i)"))) }
        #expect(chat.items.count == Chat.limit)
        #expect(chat.items.first?.id == "e-e5")
        #expect(chat.truncated)
    }

    @Test func andereEventsBekommenEigeneEintraege() {
        var chat = Chat()
        var compaction = Pirc_V1alpha1_Compaction()
        compaction.summary = "zusammengefasst"
        compaction.tokensBefore = 90_000
        chat.apply(item("e5", .compaction(compaction)))
        var branch = Pirc_V1alpha1_BranchSummary()
        branch.summary = "Zweig"
        chat.apply(item("e6", .branchSummary(branch)))
        var note = Pirc_V1alpha1_Notification()
        note.id = "n1"
        note.level = .init(rawValue: 3)! // error
        note.text = "etwas ist schiefgelaufen"
        chat.apply(item("", .notification(note)))
        var ext = Pirc_V1alpha1_ExtensionMessage()
        ext.type = "status"
        ext.text = "extension redet"
        chat.apply(item("e7", .extensionMessage(ext)))

        guard case .compaction(let sum, let before) = chat.items[0].content else {
            Issue.record("kein compaction"); return
        }
        #expect((sum, before) == ("zusammengefasst", 90_000))
        guard case .branchSummary(let bs) = chat.items[1].content else {
            Issue.record("kein branchSummary"); return
        }
        #expect(bs == "Zweig")
        guard case .notification(let level, let text) = chat.items[2].content else {
            Issue.record("keine notification"); return
        }
        #expect(level == .error)
        #expect(text == "etwas ist schiefgelaufen")
        #expect(chat.items[2].id == "n-n1")
        guard case .extensionMessage(let type, let body, _) = chat.items[3].content else {
            Issue.record("keine extensionMessage"); return
        }
        #expect((type, body) == ("status", "extension redet"))
        #expect(chat.items[3].id == "e-e7")
        // Die Einträge sind keine Nutzernachrichten.
        #expect(!chat.items.contains { $0.isUser })
    }

    @Test func nachrichtenOhneEntryIDBekommenEigeneNummern() {
        var chat = Chat()
        chat.apply(item("", user("eine")))
        chat.apply(item("", user("zwei")))
        #expect(chat.items.map(\.id) == ["u-1", "u-2"])
        #expect(chat.items.allSatisfy { $0.isUser })
    }

    @Test func spaetererToolCallHaeltDasErgebnis() {
        var chat = Chat()
        // Ein Ergebnis, das vor seinem Aufruf ankam.
        var result = Pirc_V1alpha1_ToolResult()
        result.toolCallID = "c1"
        result.text = "fertig"
        chat.apply(item("e1", .toolResult(result)))
        var call = Pirc_V1alpha1_ToolCall()
        call.toolCallID = "c1"
        call.toolName = "bash"
        call.argumentsJson = "{}"
        chat.apply(item("", .toolCall(call)))
        #expect(chat.items.count == 1)
        guard case .tool(let name, let args, _, let outcome) = chat.items[0].content else {
            Issue.record("kein tool"); return
        }
        #expect(name == "bash")
        #expect(args == "{}")
        #expect(outcome?.text == "fertig")
        // Ein Aufruf ohne eigene Entry-ID bekommt eine Nummer.
        #expect(chat.items[0].id == "c1")
    }

    @Test func extensionUiWirdÜbernommenUndLeerBleibtNil() {
        var chat = Chat()
        var empty = Pirc_V1alpha1_ExtensionUi()
        #expect(ExtensionUI(empty) == nil)
        chat.apply(extensionUI: empty)
        #expect(chat.extensionUI == nil)

        var ui = Pirc_V1alpha1_ExtensionUi()
        var w = Pirc_V1alpha1_Widget()
        w.key = "timer"
        w.lines = ["00:42"]
        w.belowEditor = true
        var s = Pirc_V1alpha1_Status()
        s.key = "modus"
        s.text = "denkt nach"
        ui.widgets = [w]
        ui.statuses = [s]
        chat.apply(extensionUI: ui)
        #expect(chat.extensionUI?.widgets.first?.id == "timer")
        #expect(chat.extensionUI?.widgets.first?.belowEditor == true)
        #expect(chat.extensionUI?.statuses.first?.text == "denkt nach")
        // Ein leerer Aufruf raeumt die ExtensionUI wieder ab.
        chat.apply(extensionUI: Pirc_V1alpha1_ExtensionUi())
        #expect(chat.extensionUI == nil)
    }

    @Test func assistantMessageTraegtModellUndVerbrauch() {
        var chat = Chat()
        var m = Pirc_V1alpha1_AssistantMessage()
        m.messageID = "m1"
        var b = Pirc_V1alpha1_ContentBlock()
        b.body = .text("hi")
        m.content = [b]
        m.stopReason = .init(rawValue: 4)! // aborted
        m.errorMessage = "abgebrochen"
        m.model = Pirc_V1alpha1_Model()
        m.model.provider = "ollama"
        m.model.id = "qwen"
        var usage = Pirc_V1alpha1_Usage()
        usage.inputTokens = 12
        usage.outputTokens = 3
        usage.cost = 0.01
        m.usage = usage
        chat.apply(item("e1", .assistantMessage(m)))
        guard case .assistant(_, _, let stop, let error, let model, let used) = chat.items[0].content else {
            Issue.record("kein assistant"); return
        }
        #expect(stop == .aborted)
        #expect(error == "abgebrochen")
        #expect(model?.displayName == "qwen")
        #expect(used == ChatUsage(input: 12, output: 3, cacheRead: 0, cacheWrite: 0, cost: 0.01))
    }

    @Test func laufendeEintraegeAendernSichBeiJedemSchritt() {
        // Der Ansichtsvergleich ist für fertige Einträge nicht mehr tief;
        // laufende müssen sich trotzdem bei jedem Schritt als geändert
        // ausweisen, sonst friert der Verlauf ein.
        var chat = Chat()
        chat.apply(delta: delta("m1", text: "Hal"), at: Date())
        let zwischen = chat.items[0]
        chat.apply(delta: delta("m1", text: "lo"), at: Date())
        #expect(chat.items[0] != zwischen, "ein Delta muss den Eintrag ändern")

        var call = Pirc_V1alpha1_ToolCall()
        call.toolCallID = "c1"
        call.toolName = "bash"
        call.argumentsJson = "{}"
        chat.apply(item("", .toolCall(call)))
        let aufruf = chat.items.last!
        var progress = Pirc_V1alpha1_ToolProgress()
        progress.toolCallID = "c1"
        progress.text = "läuft"
        chat.apply(progress: progress)
        #expect(chat.items.last! != aufruf, "Fortschritt muss den Eintrag ändern")

        var result = Pirc_V1alpha1_ToolResult()
        result.toolCallID = "c1"
        result.text = "ok"
        chat.apply(item("e1", .toolResult(result)))
        #expect(chat.items.last! != aufruf, "das Ergebnis muss den Eintrag ändern")
    }

    @Test func fertigeEintraegeVergleichenUeberIdentitaet() {
        // Dokumentiert die Vergleichsregel: Ein fertiger Eintrag ändert sich
        // nach dem Erzeugen nicht; ID, entryID, turnID und Zeitpunkt
        // entscheiden, nicht der Inhalt. Zeitstempel und laufender Zustand
        // gehören aber dazu — ein weitgeschriebener Eintrag ist nie gleich.
        var chat = Chat()
        var m = Pirc_V1alpha1_AssistantMessage()
        m.messageID = "m1"
        var b = Pirc_V1alpha1_ContentBlock()
        b.body = .text("Hallo")
        m.content = [b]
        chat.apply(item("e1", .assistantMessage(m)))
        let original = chat.items[0]

        var andererZeitstempel = original
        andererZeitstempel.at = original.at.addingTimeInterval(-60)
        #expect(andererZeitstempel != original, "ein anderer Zeitstempel ist eine andere Zeile")

        var weitergeschrieben = original
        if case .assistant(let blocks, _, _, _, _, _) = weitergeschrieben.content {
            weitergeschrieben.content = .assistant(
                blocks: blocks + [ContentBlock(kind: .text, text: " mehr")],
                streaming: true, stop: nil, error: nil, model: nil, usage: nil)
        }
        #expect(weitergeschrieben != original, "was noch läuft, ist nie gleich")
    }

    @Test func stopReasonUndStufenBildenRohwerteAb() {
        #expect(StopReason(.init(rawValue: 2)!) == .length)
        #expect(StopReason(.init(rawValue: 99)!) == nil)
        #expect(NotificationLevel(.unspecified) == .info)
        #expect(NotificationLevel(.init(rawValue: 2)!) == .warning)
        #expect(NotificationLevel(.init(rawValue: 3)!) == .error)
        #expect(ContentBlock({ var b = Pirc_V1alpha1_ContentBlock(); return b }()) == nil)
    }
}
