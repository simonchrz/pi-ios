import Foundation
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

@MainActor
@Suite struct PiClientTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func pairsListsSessionsLoadsHistoryAndPrompts() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        #expect(!client.isPaired)

        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }
        #expect(relay.helloTokens == ["tok"])

        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        #expect(session.info.title == "Test")
        #expect(session.info.shortCwd == "~/src/app")

        client.open(session.id)
        try await eventually("History geladen") { !session.chat.loading }
        #expect(session.chat.items.map(\.id) == ["e-e1"])

        try await client.prompt("zweite Frage", to: session.id)
        #expect(relay.prompts == ["zweite Frage"])
        try await eventually("Prompt im Chat") { session.chat.items.map(\.id) == ["e-e1", "e-e2"] }

        await #expect(throws: PiError.self) { try await client.abort(session.id) }

        // Das Token ist verbraucht; ein zweiter Client mit demselben Speicher
        // meldet sich ohne Token an.
        client.disconnect()
        let again = PiClient(store: store, connector: relay, deviceLabel: "test")
        #expect(again.isPaired)
        again.connect()
        try await eventually("wieder verbunden") { again.state == .ready }
        #expect(relay.helloTokens == ["tok", ""])
        again.disconnect()
    }

    @Test func sendsImagesAndKnowsWhetherModelTakesThem() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        #expect(session.acceptsImages == nil)

        client.open(session.id)
        try await eventually("Modell gefragt") { session.acceptsImages == true }
        #expect(client.imageByteLimit == (16 << 20) - (64 << 10))

        let image = PreparedImage(mimeType: "image/jpeg", data: Data([0xFF, 0xD8, 1, 2]), pixelWidth: 1, pixelHeight: 1)
        try await client.prompt("Was ist das?", images: [image], to: session.id)
        #expect(relay.promptImages.last?.map(\.mimeType) == ["image/jpeg"])
        #expect(relay.promptImages.last?.first?.data == image.data)

        // Zu groß: gar nicht erst gesendet, nichts im Chat.
        let huge = PreparedImage(mimeType: "image/jpeg", data: Data(count: client.imageByteLimit), pixelWidth: 1, pixelHeight: 1)
        await #expect(throws: ImagePreparationError.self) { try await client.prompt("x", images: [huge], to: session.id) }
        #expect(relay.prompts.count == 1)
        #expect(!session.chat.items.contains { $0.entryID == nil })
        client.disconnect()
    }

    @Test func pendingPromptShowsItsImages() {
        var chat = Chat()
        chat.addPending(text: "Bild", images: [ChatImage(mimeType: "image/png", data: Data([1]))], requestID: "r1")
        guard case .user(_, let images, _, _) = chat.items.last?.content else { Issue.record("kein Prompt"); return }
        #expect(images.count == 1)
    }

    @Test func modelWithoutImagesIsKnown() async throws {
        let relay = FakeRelay()
        relay.modelTakesImages = false
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("Modell gefragt") { session.acceptsImages == false }
        client.disconnect()
    }

    @Test func invalidTokenIsRefusedWithoutRetry() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "falsch"))
        try await eventually("abgelehnt") {
            if case .refused = client.state { return true } else { return false }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(relay.sockets.count == 1)
    }

    @Test func unpairForgetsEverything() async throws {
        let relay = FakeRelay()
        let store = MemoryStore()
        let client = PiClient(store: store, connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }
        await client.unpair()
        #expect(!client.isPaired)
        #expect(client.sessions.isEmpty)
        #expect(try store.read("relay") == nil)
        #expect(try store.read("device-key") == nil)
    }
}

@MainActor
@Suite struct SlashCommandClientTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func loadsCommandsOnOpenAndAgainAfterReload() async throws {
        let relay = FakeRelay()
        relay.extraRequests = ["list_commands", "reload", "compact", "stats_request"]
        relay.commandList = [("review", 1), ("skill:pdf", 3)]
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        #expect(session.commands == nil)

        client.open(session.id)
        try await eventually("Befehle geladen") { session.commands != nil }
        #expect(session.commands?.map(\.name) == ["review", "skill:pdf"])
        #expect(session.commands?.map(\.origin) == [.extension, .skill])
        // Erneutes Öffnen holt sie nicht noch einmal.
        client.open(session.id)
        try await Task.sleep(for: .milliseconds(50))
        #expect(relay.listCommandsCalls == 1)

        try await client.reload(session.id)
        try await eventually("Befehle nach Reload") { session.commands?.map(\.name) == ["review", "skill:pdf", "neu"] }
        #expect(relay.reloads == 1)
        #expect(relay.listCommandsCalls == 2)

        try await client.compact(session.id, instructions: "kurz")
        #expect(relay.compacts == ["kurz"])

        let stats = try await client.stats(session.id)
        #expect(stats.totalTokens == 1200)
        #expect(stats.contextUse == 0.25)
        client.disconnect()
    }

    @Test func noCommandsFromSessionsThatCannotList() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("History geladen") { !session.chat.loading }
        #expect(session.commands == nil)
        #expect(relay.listCommandsCalls == 0)
        await #expect(throws: PiError.self) { try await client.reload(session.id) }
        client.disconnect()
    }
}
