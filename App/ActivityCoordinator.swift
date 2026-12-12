import ActivityKit
import Foundation
import PiKit

/// Startet die Live Activity einer Session, sobald sie arbeitet, beendet
/// sie, sobald die Session weg ist — und bringt das Push-Token jeder
/// Activity zum Gateway und Relay (`RegisterActivity`). Inhalte (Status,
/// Detail) schickt der Host über das Relay; hier wird selbst keiner
/// geschrieben.
///
/// Die Regeln stecken in `ActivityPolicy` (PiKit, getestet); was hier
/// bleibt, ist ActivityKit- und Netzwerk-Klebeband wie bei
/// `PushCoordinator`.
@MainActor
final class ActivityCoordinator {
    private let client: PiClient
    /// Laufende Activities je Session.
    private var activities: [String: Activity<PiActivityAttributes>] = [:]
    /// Token-Stream je Session; endet mit der Activity.
    private var tokenTasks: [String: Task<Void, Never>] = [:]
    /// Token, die noch nicht gemeldet sind; beim nächsten Mal erneut.
    private var pendingTokens: [String: Data] = [:]
    /// Zuletzt erfolgreich gemeldetes Token je Session; Gleiches nicht
    /// wiederholen.
    private var enrolledTokens: [String: Data] = [:]

    init(client: PiClient) {
        self.client = client
    }

    /// Wendet `ActivityPolicy` auf die aktuelle Sessionliste an.
    func sync(_ infos: [SessionInfo]) {
        let plan = ActivityPolicy.plan(infos: infos, active: Set(activities.keys))
        if !plan.start.isEmpty || !plan.end.isEmpty {
            print("[Activity] sync: starte \(plan.start), beende \(plan.end)")
        }
        for id in plan.end { end(id) }
        for info in infos where plan.start.contains(info.id) { start(info) }
    }

    /// Wenn die Verbindung bereit ist oder die App in den Vordergrund
    /// kommt: Token, die noch nicht gemeldet sind, erneut bringen.
    func retryIfPossible() {
        for (id, token) in pendingTokens {
            Task { await self.noteToken(token, for: id) }
        }
    }

    private func start(_ info: SessionInfo) {
        guard activities[info.id] == nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("[Activity] start für \(info.id) übersprungen: Live Activities sind deaktiviert")
            return
        }
        let activity: Activity<PiActivityAttributes>
        if let existing = Activity<PiActivityAttributes>.activities.first(where: { $0.attributes.sessionID == info.id }) {
            // Nach einem App-Neustart läuft die Activity womöglich weiter:
            // die bestehende übernehmen statt eine zweite zu starten.
            activity = existing
        } else {
            let attributes = PiActivityAttributes(title: info.name, sessionID: info.id)
            let state = PiActivityContentState(status: .running, detail: "")
            do {
                activity = try Activity.request(attributes: attributes,
                                                 contentState: state,
                                                 pushType: .token)
            } catch {
                print("[Activity] request für \(info.id) fehlgeschlagen: \(error)")
                return
            }
        }
        activities[info.id] = activity
        print("[Activity] gestartet für \(info.id) (\(info.title))")
        let id = info.id
        // Hier fassen nur der MainActor und `end()` die Activity an; der
        // Task erbt den MainActor, aber der Compiler weiß nicht, dass
        // `Activity` Sendable ist.
        nonisolated(unsafe) let watched = activity
        tokenTasks[id] = Task { [weak self] in
            // Beim Übernehmen kann das Token schon da sein und der Stream
            // nichts mehr melden.
            if let token = watched.pushToken {
                await self?.noteToken(token, for: id)
            }
            for await token in watched.pushTokenUpdates {
                if Task.isCancelled { return }
                await self?.noteToken(token, for: id)
            }
        }
    }

    private func end(_ sessionID: String) {
        print("[Activity] beende \(sessionID)")
        tokenTasks[sessionID]?.cancel()
        tokenTasks[sessionID] = nil
        pendingTokens[sessionID] = nil
        enrolledTokens[sessionID] = nil
        guard let activity = activities.removeValue(forKey: sessionID) else { return }
        // Wie in start(): der Compiler weiß nicht, dass `Activity`
        // Sendable ist; auch hier fasst sie nur der MainActor an.
        nonisolated(unsafe) let ending = activity
        Task { await ending.end(nil, dismissalPolicy: .immediate) }
        Task { try? await self.client.unregisterActivity(for: sessionID) }
    }

    /// Meldet ein Token am Gateway (Art „activity") und gibt das Handle
    /// ans Relay. Scheitert es, bleibt das Token vorgemerkt.
    private func noteToken(_ token: Data, for sessionID: String) async {
        guard enrolledTokens[sessionID] != token else { return }
        pendingTokens[sessionID] = token
        guard client.state.isReady else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: Verbindung nicht bereit")
            return
        }
        guard activities[sessionID] != nil else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: Activity weg")
            return
        }
        guard let gatewayURL = client.pushGatewayURL else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: keine Gateway-URL")
            return
        }
        // Dasselbe APNs-Ziel wie der Geräte-Push (PushCoordinator).
        let gateway = PushGateway(baseURL: gatewayURL,
                                  app: PushCoordinator.bundleID,
                                  version: PushCoordinator.appVersion)
        do {
            let handle = try await gateway.register(token: token,
                                                    environment: PushCoordinator.environment,
                                                    kind: .activity)
            try await client.registerActivity(handle: handle, for: sessionID)
            enrolledTokens[sessionID] = token
            pendingTokens[sessionID] = nil
            print("[Activity] Token gemeldet für \(sessionID)")
        } catch {
            // Gateway oder Relay nicht erreichbar/ablehnend: beim nächsten
            // Mal erneut versuchen.
            print("[Activity] Melden für \(sessionID) fehlgeschlagen: \(error)")
        }
    }
}