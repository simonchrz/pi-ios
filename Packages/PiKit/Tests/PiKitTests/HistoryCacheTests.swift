import Foundation
import PiProto
import Testing
@testable import PiKit

@MainActor
private func eventually(_ what: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("nicht eingetreten: \(what)")
    throw CancellationError()
}

private func item(_ id: String) -> Pirc_V1alpha1_ConversationItem {
    var u = Pirc_V1alpha1_UserMessage()
    u.text = "Text \(id)"
    var it = Pirc_V1alpha1_ConversationItem()
    it.entryID = id
    it.turnID = id
    it.body = .userMessage(u)
    return it
}

private func history(_ ids: [String], fromEntry: Bool = false) -> Pirc_V1alpha1_History {
    var h = Pirc_V1alpha1_History()
    h.items = ids.map(item)
    h.fromEntry = fromEntry
    return h
}

@Suite struct HistoryMergeTests {
    @Test func appendsAfterTheEntryAndDropsWhatCameLater() throws {
        let cached = history(["e1", "e2", "e3"])
        let merged = try #require(HistoryMerge.merge(cached: cached, reply: history(["e4"], fromEntry: true), after: "e2"))
        #expect(merged.items.map(\.entryID) == ["e1", "e2", "e4"])
        #expect(!merged.fromEntry)
    }

    @Test func fullReplyReplaces() throws {
        let merged = try #require(HistoryMerge.merge(cached: history(["e1"]), reply: history(["x1", "x2"]), after: "e1"))
        #expect(merged.items.map(\.entryID) == ["x1", "x2"])
    }

    @Test func unknownEntryKeepsTheOldCache() {
        #expect(HistoryMerge.merge(cached: history(["e1"]), reply: history(["e9"], fromEntry: true), after: "e8") == nil)
        #expect(HistoryMerge.merge(cached: nil, reply: history(["e9"], fromEntry: true), after: "e8") == nil)
    }

    @Test func keepsAtMostTheChatLimit() {
        let ids = (0...HistoryMerge.limit).map { "e\($0)" }
        let trimmed = HistoryMerge.trimmed(history(ids))
        #expect(trimmed.items.count == HistoryMerge.limit)
        #expect(trimmed.items.first?.entryID == "e1")
        #expect(trimmed.truncated)
    }
}

@Suite struct FileHistoryCacheTests {
    @Test func storesLoadsPrunesAndForgets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileHistoryCache(directory: dir, maxSessions: 2)
        #expect(cache.load(session: "a") == nil)
        cache.store(Data([1]), session: "a")
        #expect(cache.load(session: "a") == Data([1]))
        // Fremde Zeichen landen nicht als Pfad im Dateinamen.
        cache.store(Data([2]), session: "../b")
        #expect(cache.file("../b").deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(cache.load(session: "../b") == Data([2]))
        // Älteste Datei fällt bei mehr als zwei Sessions weg.
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: cache.file("a").path)
        cache.store(Data([3]), session: "c")
        #expect(cache.load(session: "a") == nil)
        #expect(cache.load(session: "c") == Data([3]))
        cache.removeAll()
        #expect(cache.load(session: "c") == nil)
    }
}

@MainActor
@Suite struct HistoryCacheClientTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func showsCachedHistoryAndFetchesOnlyWhatIsNew() async throws {
        let relay = FakeRelay()
        relay.finishTurns = true
        let store = MemoryStore()
        let cache = MemoryHistoryCache()
        let first = PiClient(store: store, connector: relay, deviceLabel: "test", historyCache: cache)
        try first.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { first.sessions.count == 1 }
        let s1 = try #require(first.sortedSessions.first)
        first.open(s1.id)
        try await eventually("History") { !s1.chat.loading }
        #expect(relay.historyAfter == [""])
        // Ein Prompt kommt live dazu; am Turn-Ende wird gespeichert.
        try await first.prompt("zweite Frage", to: s1.id)
        try await eventually("gespeichert mit e2") {
            cache.load(session: "s1").flatMap { try? Pirc_V1alpha1_History(serializedBytes: $0) }?
                .items.map(\.entryID) == ["e1", "e2"]
        }
        first.disconnect()

        // Inzwischen kam im Terminal noch etwas dazu.
        relay.conversation.append(item("e3"))

        // Neuer App-Start: der Verlauf ist sofort da, geholt wird nur e3.
        let second = PiClient(store: store, connector: relay, deviceLabel: "test", historyCache: cache)
        second.connect()
        try await eventually("wieder gelistet") { second.sessions.count == 1 }
        let s2 = try #require(second.sortedSessions.first)
        second.open(s2.id)
        #expect(s2.chat.items.map(\.id) == ["e-e1", "e-e2"])
        try await eventually("nachgeholt") { !s2.chat.loading }
        #expect(relay.historyAfter == ["", "e2"])
        #expect(s2.chat.items.map(\.id) == ["e-e1", "e-e2", "e-e3"])
        try await eventually("Cache aktuell") {
            cache.load(session: "s1").flatMap { try? Pirc_V1alpha1_History(serializedBytes: $0) }?
                .items.map(\.entryID) == ["e1", "e2", "e3"]
        }
        second.disconnect()
    }

    @Test func unpairForgetsTheCache() async throws {
        let relay = FakeRelay()
        let cache = MemoryHistoryCache()
        cache.store(Data([1]), session: "s1")
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test", historyCache: cache)
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        await client.unpair()
        try await eventually("vergessen") { cache.load(session: "s1") == nil }
    }
}
