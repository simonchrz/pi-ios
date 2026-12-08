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

        // Schon der Text passt in keinen Frame: eigene Meldung, nichts gesendet.
        let tooLong = String(repeating: "x", count: client.imageByteLimit + 1)
        #expect(throws: PromptSizeError.self) { try client.imageRoom(for: tooLong) }
        await #expect(throws: PromptSizeError.self) { try await client.prompt(tooLong, to: session.id) }
        #expect(relay.prompts.count == 1)
        #expect(!session.chat.items.contains { $0.entryID == nil })
        #expect(try client.imageRoom(for: "abc") == client.imageByteLimit - 3)
        client.disconnect()
    }

    @Test func ruhtOhneWLANUndVerbindetBeiRückkehrSofort() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: URL(string: "ws://192.168.178.69:8443/v1alpha1")!, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }

        client.networkChanged(NetPath(satisfied: true, usesLAN: false))
        #expect(client.state == .offline(reason: NetworkGate.noLAN))
        // Auch der Wechsel in den Vordergrund verbindet nicht ohne WLAN.
        client.connect()
        #expect(client.state == .offline(reason: NetworkGate.noLAN))

        client.networkChanged(NetPath(satisfied: true, usesLAN: true))
        try await eventually("wieder verbunden") { client.state == .ready }

        // Im Hintergrund getrennt: Ein Netzwechsel verbindet nicht.
        client.disconnect()
        client.networkChanged(NetPath(satisfied: true, usesLAN: false))
        client.networkChanged(NetPath(satisfied: true, usesLAN: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(client.state == .idle)
    }

    @Test func lädtÄltereNachrichtenBisZumChatLimit() async throws {
        let relay = FakeRelay()
        relay.conversation = (1...250).map { n in
            var u = Pirc_V1alpha1_UserMessage()
            u.text = "Frage \(n)"
            var it = Pirc_V1alpha1_ConversationItem()
            it.entryID = "e\(n)"
            it.turnID = "e\(n)"
            it.body = .userMessage(u)
            return it
        }
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        client.open(session.id)
        try await eventually("History geladen") { !session.chat.loading }
        #expect(session.chat.items.count == Int(PiClient.historyLimit))
        #expect(session.chat.canLoadOlder)

        client.loadOlder(session.id)
        try await eventually("ältere geladen") { session.chat.items.count == 250 }
        #expect(relay.historyLimits.last == UInt32(Chat.limit))
        #expect(relay.historyAfter.last == "")
        #expect(!session.chat.truncated)
        #expect(!session.chat.canLoadOlder)
        #expect(session.chat.items.first?.id == "e-e1")
        client.disconnect()
    }

    @Test func pendingPromptShowsItsImages() {
        var chat = Chat()
        chat.addPending(text: "Bild", images: [ChatImage(mimeType: "image/png", data: Data([1]))], requestID: "r1")
        guard case .user(_, let images, _, _) = chat.items.last?.content else { Issue.record("kein Prompt"); return }
        #expect(images.count == 1)
    }

    @Test func answersQuestionnaire() async throws {
        let relay = FakeRelay()
        relay.withQuestionnaire = true
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)

        let question = try #require(session.info.questions.first)
        #expect(question.kind == .questionnaire)
        #expect(question.answerable)
        #expect(question.items.map(\.header) == ["Eins", "Zwei"])
        #expect(question.items[1].multiSelect)

        try await client.answer(question.id, with: .questionnaire([
            QuestionnaireReply(options: [0]),
            QuestionnaireReply(options: [1, 0], text: "beide"),
        ]), in: session.id)
        let sent = try #require(relay.answers.first)
        #expect(sent.replies.count == 2)
        #expect(sent.replies[0].options == [0])
        #expect(sent.replies[0].text == "")
        #expect(sent.replies[1].options == [1, 0])
        #expect(sent.replies[1].text == "beide")
        client.disconnect()
    }

    @Test func sendsFilesAsChunksBeforeThePrompt() async throws {
        let relay = FakeRelay()
        relay.maxFrameBytes = 256 << 10
        relay.extraRequests = ["attachment_chunk"]
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)

        // Größer als ein Frame: muss in mehreren Chunks unter dem Limit gehen.
        let file = PreparedFile(name: "notizen.txt", mimeType: "text/plain",
                                data: Data((0..<400_000).map { UInt8($0 % 251) }))
        try await client.prompt("liest sich?", files: [file], to: session.id)

        let limit = client.imageByteLimit
        #expect(limit == (256 << 10) - (64 << 10))
        #expect(!relay.chunks.isEmpty)
        #expect(relay.chunks.allSatisfy { $0.data.count <= limit })
        #expect(relay.chunks.allSatisfy { $0.id == file.id })
        #expect(relay.chunks.map(\.offset) == stride(from: 0, to: 400_000, by: limit).map { $0 })
        #expect(relay.chunks.reduce(Data()) { $0 + $1.data } == file.data)
        let attachment = try #require(relay.promptAttachments.last?.first)
        #expect(attachment.id == file.id)
        #expect(attachment.name == "notizen.txt")
        #expect(attachment.mimeType == "text/plain")
        #expect(attachment.size == 400_000)
        client.disconnect()
    }

    @Test func refusesFilesWithoutAttachmentChunkSupport() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)
        let file = PreparedFile(name: "x.txt", mimeType: "text/plain", data: Data("hi".utf8))
        await #expect(throws: PiError.self) {
            try await client.prompt("anhang", files: [file], to: session.id)
        }
        #expect(relay.prompts.isEmpty)
        #expect(relay.chunks.isEmpty)
        client.disconnect()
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

    @Test func stopsAfterAbortingABusyTurn() async throws {
        let relay = FakeRelay()
        relay.extraRequests = ["stop"]
        relay.busyOnStop = true
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        let session = try #require(client.sortedSessions.first)

        // Erster Stop: BUSY; die App bricht erst den Turn ab und stoppt dann.
        try await client.stop(session.id)
        #expect(relay.stopCalls == 2)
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

    /// Ein Rechner, der auf Freigabe wartet (Proto, wie er vom Relay kommt).
    private func pendingHost(_ byte: UInt8, label: String) -> Pirc_V1alpha1_PendingHost {
        var h = Pirc_V1alpha1_PendingHost()
        h.publicKey = Data(repeating: byte, count: 32)
        h.label = label
        h.software = "pirc-extension/0.1.0"
        h.remote = "192.168.1.2:51234"
        return h
    }

    /// Ein registriertes Gerät (Proto, wie es vom Relay kommt).
    private func registeredKey(_ byte: UInt8, role: Pirc_V1alpha1_Role, label: String) -> Pirc_V1alpha1_RegisteredKey {
        var k = Pirc_V1alpha1_RegisteredKey()
        k.publicKey = Data(repeating: byte, count: 32)
        k.role = role
        k.label = label
        k.online = true
        return k
    }

    @Test func approvesAndRejectsPendingHosts() async throws {
        let relay = FakeRelay()
        relay.waitingHosts = [pendingHost(7, label: "mac-buch"), pendingHost(8, label: "anderer")]
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        try await eventually("wartende Hosts") { client.pendingHosts.count == 2 }

        let mac = try #require(client.pendingHosts.first { $0.label == "mac-buch" })
        try await client.approveHost(mac, label: "Mac Buch")
        try await eventually("Host freigegeben") { !client.pendingHosts.contains { $0.label == "mac-buch" } }
        #expect(relay.approvedLabels.contains("Mac Buch"))

        let other = try #require(client.pendingHosts.first)
        try await client.rejectHost(other)
        try await eventually("Host abgelehnt") { relay.rejectedKeys.count == 1 }
        client.disconnect()
    }

    @Test func renamesAndRemovesKeysAndIssuesToken() async throws {
        let relay = FakeRelay()
        relay.knownKeys = [
            registeredKey(1, role: .host, label: "mac-buch"),
            registeredKey(2, role: .client, label: "iphone"),
        ]
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("Session gelistet") { client.sessions.count == 1 }
        try await eventually("Geräte") { client.registeredKeys.count == 2 }

        let mac = try #require(client.registeredKeys.first { $0.label == "mac-buch" })
        try await client.renameKey(mac, to: "Mac Buch")
        try await eventually("umbenannt") { relay.renamedLabels.count == 1 }
        #expect(relay.renamedLabels.first?.1 == "Mac Buch")

        let iphone = try #require(client.registeredKeys.first { $0.label == "iphone" })
        try await client.removeKey(iphone)
        try await eventually("entfernt") { relay.removedKeys.count == 1 }

        let issued = try await client.issueToken(role: .client, label: "neues Gerät")
        #expect(issued.token == "neu-tok")
        #expect(issued.expiresAt != nil)
        #expect(relay.issuedTokens.first?.0 == .client)
        client.disconnect()
    }
}
