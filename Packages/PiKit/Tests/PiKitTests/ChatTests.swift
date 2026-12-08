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
}
