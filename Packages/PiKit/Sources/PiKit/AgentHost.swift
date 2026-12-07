import Foundation

/// Ein Rechner, auf dem die App neue Agents starten kann oder könnte.
///
/// Gestartet wird über einen laufenden pi mit Launcher (neben ihm, in seiner
/// tmux-Session oder seinem herdr-Workspace), den zuletzt gestarteten
/// zuerst, oder, wenn keiner da ist, über den Launcher-Prozess des Rechners
/// (`pi --pirc-launcher`, SessionAnnouncement.starts_agents).
public struct AgentHost: Identifiable, Equatable, Sendable {
    public var id: String
    /// Wie der Rechner heißt (Label beim Relay, sonst sein Hostname).
    public var name: String
    /// Der Prozess, an den Launch, CheckFolder und ListPastSessions gehen;
    /// nil, wenn hier gerade kein Agent starten kann.
    public var targetID: String?
    /// Wie ein neuer Agent öffnet ("neues tmux-Fenster"), so wie pi es sagt.
    public var methodLabel: String
    public var methodDescription: String
    /// Warum kein Agent starten kann, wenn pi es sagt.
    public var unavailableReason: String
    /// Ordner der laufenden Sessions, die zuletzt gestartete zuerst.
    public var liveFolders: [String]

    public var canLaunch: Bool { targetID != nil }

    /// Fasst die Prozesse je Rechner zusammen. `processes` sind Sessions und
    /// Launcher-Prozesse gemischt.
    public static func collect(_ processes: [SessionInfo]) -> [AgentHost] {
        let byHost = Dictionary(grouping: processes, by: \.hostID)
        return byHost.map { hostID, all in
            let sessions = all.filter { !$0.startsAgents }
                .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
            let launchers = all.filter(\.startsAgents)
            let beside = sessions.first { !$0.launcher.isEmpty && $0.takes("launch") }
            let own = launchers.first { $0.takes("launch") }
            let target = beside ?? own
            let any = all.first { !$0.hostLabel.isEmpty } ?? all[0]
            var folders: [String] = []
            for s in sessions where !s.cwd.isEmpty && !folders.contains(s.cwd) { folders.append(s.cwd) }
            return AgentHost(
                id: hostID,
                name: any.hostLabel.isEmpty ? any.hostname : any.hostLabel,
                targetID: target?.id,
                methodLabel: target?.launcherLabel ?? "",
                methodDescription: target?.launcherDescription ?? "",
                unavailableReason: target == nil ? (all.first { !$0.launcherUnavailable.isEmpty }?.launcherUnavailable ?? "") : "",
                liveFolders: folders
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
