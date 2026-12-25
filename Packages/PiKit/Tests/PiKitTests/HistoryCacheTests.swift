import Foundation
import PiProto
import SwiftProtobuf
import Synchronization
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
        relay.pauseHistory()
        second.open(s2.id)
        // Disk-Cache erscheint unabhängig von der noch angehaltenen Netzantwort.
        try await eventually("Cache vor Netzantwort") {
            relay.hasHeldHistory && s2.chat.items.map(\.id) == ["e-e1", "e-e2"]
        }
        // Live-Events und lokale Platzhalter während des History-Abrufs.
        try await second.prompt("vierte Frage", to: s2.id)
        #expect(s2.chat.items.last?.id.hasPrefix("r-") == true)
        relay.releaseHistory()
        try await eventually("nachgeholt") {
            !s2.chat.loading && s2.chat.items.map(\.id) == ["e-e1", "e-e2", "e-e3", "e-e4"]
        }
        #expect(relay.historyAfter == ["", "e2"])
        try await eventually("Cache aktuell") {
            cache.load(session: "s1").flatMap { try? Pirc_V1alpha1_History(serializedBytes: $0) }?
                .items.map(\.entryID) == ["e1", "e2", "e3", "e4"]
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


/// Der Test kann einen laufenden Cache-Read gezielt anhalten, ohne den
/// MainActor zu blockieren. Beim alten synchronen Pfad schlägt der Test fehl.
private final class GatedHistoryCache: HistoryCache {
    private let data: Data
    private let started = Mutex<Bool?>(nil)
    private let gate = DispatchSemaphore(value: 0)

    init(_ data: Data) { self.data = data }
    var loadOnMain: Bool? { started.withLock { $0 } }
    func release() { gate.signal() }

    func load(session: String) -> Data? {
        started.withLock { $0 = Thread.isMainThread }
        _ = gate.wait(timeout: .now() + 2)
        return data
    }
    func store(_ data: Data, session: String) {}
    func removeAll() {}
}

extension HistoryCacheClientTests {
    @Test func slowCacheDoesNotBlockMainActorOrRestoreAfterDisconnect() async throws {
        let relay = FakeRelay()
        let bytes: Data = try history(["alt"]).serializedBytes()
        let cache = GatedHistoryCache(bytes)
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test", historyCache: cache)
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("Cache-Read läuft") { cache.loadOnMain != nil }
        #expect(cache.loadOnMain == false)
        #expect(session.chat.items.isEmpty)
        client.disconnect()
        cache.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.chat.items.isEmpty)
        #expect(relay.historyAfter.isEmpty)
    }
}

extension HistoryMergeTests {
    @Test func preservesOnlyCurrentUnconfirmedPromptsWhenInstallingHistory() {
        var current = Chat()
        current.addPending(text: "entfernt", requestID: "gone")
        var snapshot = current
        var confirmation = item("confirmed")
        confirmation.userMessage.requestID = "confirmed"
        var response = Pirc_V1alpha1_History()
        response.items = [confirmation]
        snapshot.apply(history: response, after: nil)
        current.removePending(requestID: "gone")
        current.addPending(text: "bestätigt", requestID: "confirmed")
        current.addPending(text: "neu", requestID: "new")
        current.installHistory(snapshot)
        #expect(current.items.map(\.id) == ["e-confirmed", "r-new"])
    }

    @Test func keepsUnsavedServerUserMessageWithoutDuplicatingPendingPrompt() {
        var current = Chat()
        current.addPending(text: "lokal", requestID: "req")
        var server = item("")
        server.userMessage.requestID = "req"
        var response = Pirc_V1alpha1_History()
        response.items = [server]
        var snapshot = current
        snapshot.removeLocalPendingForHistory()
        snapshot.apply(history: response, after: nil)
        current.installHistory(snapshot)
        #expect(current.items.map(\.id) == ["r-req"])
        guard case .user(let text, _, _, _) = current.items.first?.content else {
            Issue.record("Server-Nachricht fehlt")
            return
        }
        #expect(text == "Text ")
    }
}
