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

@Suite struct AgentHostTests {
    func info(host: UInt8, instance: String, launcher: String = "", startsAgents: Bool = false,
              started: TimeInterval = 0, cwd: String = "", unavailable: String = "",
              requests: [String] = ["launch"]) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: host, count: 32)
        r.instanceID = instance
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        e.hostLabel = "rechner\(host)"
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.launcher = launcher
        a.launcherLabel = launcher.isEmpty ? "" : "neues \(launcher)-Fenster"
        a.startsAgents = startsAgents
        a.startedAt = .init(date: Date(timeIntervalSince1970: started))
        a.cwd = cwd
        a.launcherUnavailable = unavailable
        a.requests = requests
        return SessionInfo(entry: e, announcement: a)
    }

    @Test func prefersNewestSessionWithLauncherOverLauncherProcess() {
        let hosts = AgentHost.collect([
            info(host: 1, instance: "alt", launcher: "tmux", started: 1, cwd: "/a"),
            info(host: 1, instance: "neu", launcher: "tmux", started: 2, cwd: "/b"),
            info(host: 1, instance: "l", launcher: "tmux", startsAgents: true),
        ])
        #expect(hosts.count == 1)
        #expect(hosts[0].targetID == info(host: 1, instance: "neu").id)
        #expect(hosts[0].liveFolders == ["/b", "/a"])
        #expect(hosts[0].methodLabel == "neues tmux-Fenster")
    }

    @Test func fallsBackToLauncherProcess() {
        let hosts = AgentHost.collect([
            info(host: 1, instance: "s", cwd: "/a"),
            info(host: 1, instance: "l", launcher: "tmux", startsAgents: true),
        ])
        #expect(hosts[0].targetID == info(host: 1, instance: "l").id)
    }

    @Test func sessionThatDoesNotTakeLaunchIsNoTarget() {
        let hosts = AgentHost.collect([info(host: 1, instance: "s", launcher: "tmux", requests: ["prompt"])])
        #expect(!hosts[0].canLaunch)
    }

    @Test func saysWhyNothingCanLaunch() {
        let hosts = AgentHost.collect([
            info(host: 1, instance: "s", unavailable: "tmux ist nicht installiert"),
            info(host: 2, instance: "t", launcher: "herdr"),
        ])
        #expect(hosts.map(\.name) == ["rechner1", "rechner2"])
        #expect(!hosts[0].canLaunch)
        #expect(hosts[0].unavailableReason == "tmux ist nicht installiert")
        #expect(hosts[1].canLaunch)
    }
}

@MainActor
@Suite struct LaunchTests {
    let relayURL = URL(string: "ws://relay.test:8443/v1alpha1")!

    @Test func launcherProcessIsNoSessionButStartsAgents() async throws {
        let relay = FakeRelay()
        relay.withLauncher = true
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 && client.launchers.count == 1 }
        let host = try #require(client.agentHosts.first)
        #expect(host.canLaunch)
        #expect(host.methodLabel == "neue tmux-Session")

        // Ordner: erst die laufenden, dann gespeicherte, neueste zuerst, ohne Doppelte.
        let folders = await client.folders(on: host)
        #expect(folders == ["/Users/simon/src/app", "/Users/simon/src/neu", "/Users/simon/src/alt"])

        try await client.checkFolder("~/src/app", on: host)
        await #expect(throws: PiError.self) { try await client.checkFolder("~/gibtsnicht", on: host) }

        let id = try await client.launch(in: "~/src/app", name: "Neu", on: host)
        #expect(relay.launches.map(\.cwd) == ["~/src/app"])
        #expect(relay.launches.map(\.name) == ["Neu"])
        #expect(relay.launchedTo == ["l1"])
        let session = try #require(client.sessions[id])
        #expect(session.info.launchID == relay.launches[0].requestID)
        client.disconnect()
    }

    @Test func launchesBesideRunningSession() async throws {
        let relay = FakeRelay()
        relay.sessionLaunches = true
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        let host = try #require(client.agentHosts.first)
        _ = try await client.launch(in: "~/src/app", name: "", on: host)
        #expect(relay.launchedTo == ["i1"])
        client.disconnect()
    }

    @Test func noLauncherNoLaunch() async throws {
        let relay = FakeRelay()
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 }
        let host = try #require(client.agentHosts.first)
        #expect(!host.canLaunch)
        #expect(host.unavailableReason == "pi läuft nicht in tmux")
        await #expect(throws: PiError.self) { _ = try await client.launch(in: "~", name: "", on: host) }
        #expect(relay.launches.isEmpty)
        client.disconnect()
    }

    @Test func launchedAgentGetsItsNameAndFolderUsesHaveDates() async throws {
        let relay = FakeRelay()
        relay.withLauncher = true
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.sessions.count == 1 && client.launchers.count == 1 }
        let host = try #require(client.agentHosts.first)

        // Laufende Ordner gelten als jetzt benutzt, gespeicherte mit ihrem Datum.
        let before = Date()
        let uses = await client.folderUses(on: host)
        #expect(uses.map(\.path) == ["/Users/simon/src/app", "/Users/simon/src/neu", "/Users/simon/src/alt"])
        #expect((uses[0].lastUsed ?? .distantPast) >= before.addingTimeInterval(-1))
        #expect(uses[1].lastUsed == Date(timeIntervalSince1970: 1001))
        #expect(uses[2].lastUsed == Date(timeIntervalSince1970: 1000))

        // Ein Name wird nach dem Start auf die neue Session gesetzt, ohne Leerraum.
        _ = try await client.launch(in: "~/src/app", name: "  Neu  ", on: host)
        #expect(relay.renames == ["Neu"])
        client.disconnect()
    }

    @Test func silentLaunchTimesOut() async throws {
        let relay = FakeRelay()
        relay.withLauncher = true
        relay.launchAnnounces = false
        let client = PiClient(store: MemoryStore(), connector: relay, deviceLabel: "test")
        client.launchTimeout = .milliseconds(100)
        try client.pair(with: JoinLink(relay: relayURL, token: "tok"))
        try await eventually("gelistet") { client.launchers.count == 1 }
        let host = try #require(client.agentHosts.first)
        do {
            _ = try await client.launch(in: "~/src/app", name: "", on: host)
            Issue.record("Start ohne Meldung hätte scheitern müssen")
        } catch let error as PiError {
            #expect(error.code == .timeout)
        }
        #expect(relay.launches.count == 1)
        #expect(client.sessions.count == 1)
        client.disconnect()
    }

    @Test func forgetsTheOldestLaunchesFirst() {
        let client = PiClient(store: MemoryStore(), connector: FakeRelay(), deviceLabel: "test")
        for i in 0...PiClient.launchMemory { client.noteLaunched("l\(i)", session: "s\(i)") }
        #expect(!client.knowsLaunch("l0"))
        #expect(client.knowsLaunch("l1"))
        #expect(client.knowsLaunch("l\(PiClient.launchMemory)"))
        // Dieselbe Session noch einmal gemeldet: kein neuer Platz verbraucht.
        client.noteLaunched("l1", session: "s1")
        #expect(client.knowsLaunch("l1"))
        #expect(client.knowsLaunch("l2"))
    }
}
