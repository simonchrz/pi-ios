import Foundation
import PiProto
import Testing
@testable import PiKit

// Die Aktionen aus SessionActions.swift und PiClient+Requests.swift gegen
// den FakeRelay: pastSessions, tree/navigate, resume/clone/fork, die
// Reload-Fehlerpfad, den Busy-Kreislauf von stop sowie Modell und Rename.

@MainActor
private func ready(_ extra: [String] = []) async throws -> (relay: FakeRelay, client: PiClient, id: String) {
    let relay = FakeRelay()
    relay.extraRequests = extra
    let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
    try client.pair(with: JoinLink(relay: URL(string: "ws://relay.test:8443/v1alpha1")!, token: "tok"))
    for _ in 0..<300 {
        if let session = client.sortedSessions.first { return (relay, client, session.id) }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Session nicht gelistet")
    throw CancellationError()
}

@MainActor
@Suite struct SessionActionTests {
    @Test func pastSessionsKommtMitTiteln() async throws {
        let (relay, client, id) = try await ready(["list_past_sessions"])
        let (sessions, truncated) = try await client.pastSessions(id, allFolders: false)
        #expect(sessions.count == 3)
        #expect(!truncated)
        #expect(sessions.map(\.path) == ["/sessions/s0.json", "/sessions/s1.json", "/sessions/s2.json"])
        #expect(sessions.map(\.title) == ["erste", "prompt 1", "prompt 2"])
        #expect(sessions.last?.modifiedAt != nil)
        client.disconnect()
    }

    @Test func treeZeigtAktuellenZweigUndNavigateGeht() async throws {
        let (relay, client, id) = try await ready(["list_tree", "navigate_tree"])
        let (branches, truncated) = try await client.tree(id)
        #expect(branches.count == 2)
        #expect(!truncated)
        #expect(branches.first?.current == true)
        #expect(branches.map(\.id) == ["leaf-aktuell", "leaf-alt"])
        #expect(branches.map(\.prompt) == ["aktuelle Frage", "alte Frage"])

        try await client.navigate(to: "leaf-alt", summarize: true, in: id)
        #expect(relay.navigates.count == 1)
        #expect(relay.navigates[0].entryID == "leaf-alt")
        #expect(relay.navigates[0].summarize)
        client.disconnect()
    }

    @Test func resumeCloneUndForkGehenRaus() async throws {
        let (relay, client, id) = try await ready(["resume", "clone", "fork"])
        try await client.resume("/sessions/alt.json", in: id)
        try await client.clone(id)
        try await client.fork(at: "e2", in: id)
        #expect(relay.resumedPaths == ["/sessions/alt.json"])
        #expect(relay.clones == 1)
        #expect(relay.forks == ["e2"])
        client.disconnect()
    }

    @Test func fehlgeschlagenerReloadLaesstSichWiederholen() async throws {
        let (relay, client, id) = try await ready(["reload", "list_commands"])
        relay.refuseReload = true
        await #expect(throws: PiError.self) { try await client.reload(id) }
        relay.refuseReload = false
        try await client.reload(id)
        #expect(relay.reloads == 2)
        client.disconnect()
    }

    @Test func stopGibtNachZehnVersuchenAuf() async throws {
        let (relay, client, id) = try await ready(["stop", "abort"])
        relay.alwaysBusy = true
        await #expect(throws: PiError.self) { try await client.stop(id) }
        #expect(relay.stopCalls == 11)
        client.disconnect()
    }

    @Test func stopSagtWelcherTextZuSehenIst() async throws {
        let (relay, client, id) = try await ready(["stop", "abort"])
        relay.alwaysBusy = true
        do {
            try await client.stop(id)
            Issue.record("stop haette schiefgehen muessen")
        } catch let e as PiError {
            #expect(e.message.hasSuffix("bitte im Terminal abbrechen (Esc)."))
        }
        client.disconnect()
    }

    @Test func modelsListetUndWaehlt() async throws {
        let (relay, client, id) = try await ready(["set_model", "set_thinking_level", "new_session", "rename"])
        let (models, current) = try await client.models(id)
        #expect(models.map(\.id) == ["ollama/qwen"])
        #expect(current?.provider == "ollama")

        try await client.setModel(ModelRef(provider: "ollama", id: "qwen3"), for: id)
        #expect(relay.setModels.last?.id == "qwen3")

        try await client.setThinking(.medium, for: id)
        #expect(relay.thinkingLevels.last == .init(rawValue: ThinkingLevel.medium.rawValue)!)

        try await client.newSession(id)
        #expect(relay.newSessions == 1)

        try await client.rename(id, to: "Neu")
        #expect(relay.renames == ["Neu"])
        client.disconnect()
    }
}