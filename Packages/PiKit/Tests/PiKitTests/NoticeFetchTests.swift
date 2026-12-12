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

/// Eine Session mit Notice, wie sie aus der Sessionliste kommt.
private func session(_ instance: String, notice: UInt64?, kind: Pirc_V1alpha1_NoticeKind = .finished,
                     text: String = "fertig", muted: Bool = false, launcher: Bool = false) -> SessionInfo {
    var r = Pirc_V1alpha1_SessionRef()
    r.hostKey = Data(repeating: 7, count: 32)
    r.sessionID = "s-\(instance)"
    r.instanceID = instance
    var a = Pirc_V1alpha1_SessionAnnouncement()
    a.name = "Sitzung \(instance)"
    if let notice {
        a.notice.number = notice
        a.notice.kind = kind
        a.notice.text = text
    }
    a.notificationsMuted = muted
    a.startsAgents = launcher
    var e = Pirc_V1alpha1_SessionEntry()
    e.session = r
    e.hostLabel = "mac"
    e.payload = try! a.serializedBytes()
    return SessionInfo(entry: e, announcement: a)
}

/// Was die Notification-Extension nach einem Push meldet (NoticeNews) und
/// wie sie liest (NoticeFetch, NoticeShare).
@Suite struct NoticeNewsTests {
    @Test func meldetNurNeuereNotices() {
        let a = session("a", notice: 100), b = session("b", notice: 200)
        let shown = ShownNotices(numbers: [a.id: 100, b.id: 150], since: 50)
        let (alerts, next) = NoticeNews.news(shown, [a, b], now: 300)
        #expect(alerts.map(\.sessionID) == [b.id])
        #expect(alerts.first?.identifier == "\(b.id)-200")
        #expect(alerts.first?.body == "fertig")
        #expect(next == ShownNotices(numbers: [a.id: 100, b.id: 200], since: 300))
    }

    @Test func neueSessionNurMitSpaetererNotice() {
        let alt = session("alt", notice: 40), neu = session("neu", notice: 60)
        // Ohne since: eine unbekannte Session ist nie neu.
        #expect(NoticeNews.news(ShownNotices(), [alt, neu], now: 70).alerts.isEmpty)
        // Mit since: nur, was danach kam.
        let (alerts, _) = NoticeNews.news(ShownNotices(since: 50), [alt, neu], now: 70)
        #expect(alerts.map(\.sessionID) == [neu.id])
    }

    @Test func stummUndLauncherMeldenNichts() {
        let stumm = session("stumm", notice: 90, muted: true)
        let launcher = session("l", notice: 90, launcher: true)
        let (alerts, next) = NoticeNews.news(ShownNotices(numbers: [stumm.id: 10, launcher.id: 10]), [stumm, launcher], now: 99)
        #expect(alerts.isEmpty)
        // Stumm gilt als gezeigt; der Launcher wird vergessen.
        #expect(next.numbers == [stumm.id: 90])
    }

    @Test func frageIstNichtBeantwortbar() {
        let q = session("q", notice: 5, kind: .question, text: "Weiter?")
        let alert = NoticeNews.news(ShownNotices(numbers: [q.id: 1]), [q], now: 6).alerts.first
        #expect(alert?.replyable == false)
        #expect(alert?.body == "Weiter?")
    }

    @Test func gesehenNimmtAlles() {
        let a = session("a", notice: 7), b = session("b", notice: nil)
        #expect(ShownNotices.seen([a, b], at: 9) == ShownNotices(numbers: [a.id: 7, b.id: 0], since: 9))
    }
}

@MainActor
@Suite struct NoticeFetchTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    private func tempStore() -> NoticeShareStore {
        NoticeShareStore(file: FileManager.default.temporaryDirectory
            .appending(path: "notices-\(UUID().uuidString)/notices.json"))
    }

    @Test func liestMitNurLeseSchluessel() async throws {
        let relay = FakeRelay()
        relay.notice = (42, .finished, "Alles erledigt")
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("verbunden") { client.state == .ready }

        let store = tempStore()
        try await client.ensureReadKey(in: store)
        let share = store.load()
        #expect(share.relay == relayURL)
        let seed = try #require(share.readKey)
        #expect(relay.readKeys.count == 1)

        // Ein zweites Mal ändert nichts: derselbe Schlüssel, nichts neu gemeldet.
        try await client.ensureReadKey(in: store)
        #expect(store.load().readKey == seed)

        let sessions = try await NoticeFetch.sessions(relay: relayURL, key: try DeviceKey(rawRepresentation: seed),
                                                      connector: relay, timeout: .seconds(2))
        #expect(sessions.map(\.name) == ["Test"])
        #expect(sessions.first?.notice?.number == 42)

        let (alerts, _) = NoticeNews.news(ShownNotices(numbers: [sessions[0].id: 41]), sessions, now: 1)
        #expect(alerts.first?.title == "Test ist fertig")
        #expect(alerts.first?.body == "Alles erledigt")
    }

    @Test func vollerSchluesselGiltNicht() async throws {
        let relay = FakeRelay()
        let key = DeviceKey()
        relay.registered.insert(key.publicKey)
        await #expect(throws: NoticeFetchError.notReadOnly) {
            _ = try await NoticeFetch.sessions(relay: relayURL, key: key, connector: relay, timeout: .seconds(2))
        }
    }

    @Test func unbekannterSchluesselWirdAbgelehnt() async throws {
        let relay = FakeRelay()
        relay.validTokens = []
        await #expect(throws: NoticeFetchError.self) {
            _ = try await NoticeFetch.sessions(relay: relayURL, key: DeviceKey(), connector: relay, timeout: .seconds(2))
        }
    }

    @Test func gemeinsameDateiUeberstehtUmlauf() throws {
        let store = tempStore()
        #expect(store.load() == NoticeShare())
        try store.update { $0.shown = ShownNotices(numbers: ["x": 3], since: 4) }
        #expect(store.load().shown.numbers == ["x": 3])
    }
}
