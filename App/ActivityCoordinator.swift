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
    /// Ob Live Activity gezeigt wird (Einstellungen).
    private let settings: PiSettings
    /// Laufende Activities je Session.
    private var activities: [String: Activity<PiActivityAttributes>] = [:]
    /// Token- und Zustands-Beobachtung je Session; enden mit der Activity.
    private var watchTasks: [String: [Task<Void, Never>]] = [:]
    /// Das neueste Token je Session, gemeldet oder nicht.
    private var latestTokens: [String: Data] = [:]
    /// Das Gateway-Handle je Session und für welches Token es gilt: nach
    /// einem Reconnect geht nur das Handle erneut ans Relay, ohne neue
    /// Registrierung am Gateway (dessen Register-Limit gilt je Adresse).
    private var handles: [String: (token: Data, handle: PushHandle)] = [:]
    /// Sessions, deren Handle das Relay auf der aktuellen Verbindung hat.
    /// Leert sich bei jedem Verbindungsverlust: Das Relay hält Handles nur
    /// im Speicher, nach seinem Neustart sind sie weg.
    private var enrolled: Set<String> = []
    /// Im laufenden Turn weggewischt: keine neue Activity bis zum nächsten
    /// (`ActivityPolicy.stillDismissed`).
    private var dismissed: Set<String> = []

    init(client: PiClient, settings: PiSettings) {
        self.client = client
        self.settings = settings
    }

    /// Wendet `ActivityPolicy` auf die aktuelle Sessionliste an.
    func sync(_ infos: [SessionInfo]) {
        dismissed = ActivityPolicy.stillDismissed(dismissed, infos: infos)
        let plan = ActivityPolicy.plan(infos: infos, active: Set(activities.keys), dismissed: dismissed,
                                       enabled: settings.liveActivityEnabled)
        if !plan.start.isEmpty || !plan.end.isEmpty {
            print("[Activity] sync: starte \(plan.start), beende \(plan.end)")
        }
        for id in plan.end { end(id) }
        for info in infos where plan.start.contains(info.id) { start(info) }
    }

    /// Die Verbindung zum Relay ist weg: Was es an Handles hatte, gilt
    /// nicht mehr als sicher angekommen. Beim nächsten `isReady` gehen sie
    /// erneut hin (`retryIfPossible`).
    func connectionLost() {
        enrolled.removeAll()
    }

    /// Wenn die Verbindung bereit ist oder die App in den Vordergrund
    /// kommt: jedes Token, dessen Handle das Relay nicht sicher hat, melden.
    func retryIfPossible() {
        for id in activities.keys where !enrolled.contains(id) {
            guard let token = latestTokens[id] else { continue }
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
        if let existing = Activity<PiActivityAttributes>.activities.first(where: {
            $0.attributes.sessionID == info.id && $0.activityState == .active
        }) {
            // Nach einem App-Neustart läuft die Activity womöglich weiter:
            // die bestehende übernehmen statt eine zweite zu starten.
            activity = existing
        } else {
            let attributes = PiActivityAttributes(title: info.name, sessionID: info.id)
            let state = PiActivityContentState(status: .running, detail: "")
            do {
                activity = try Activity.request(attributes: attributes,
                                                 content: .init(state: state, staleDate: nil),
                                                 pushType: .token)
            } catch {
                print("[Activity] request für \(info.id) fehlgeschlagen: \(error)")
                return
            }
        }
        activities[info.id] = activity
        print("[Activity] gestartet für \(info.id) (\(info.title))")
        let id = info.id
        let activityID = activity.id
        // Hier fassen nur der MainActor und `end()` die Activity an; die
        // Tasks erben den MainActor, aber der Compiler weiß nicht, dass
        // `Activity` Sendable ist.
        nonisolated(unsafe) let watched = activity
        let tokens = Task { [weak self] in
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
        let states = Task { [weak self] in
            for await state in watched.activityStateUpdates {
                if Task.isCancelled { return }
                if state == .dismissed || state == .ended {
                    self?.lost(id, activityID: activityID, state: state)
                    return
                }
            }
        }
        watchTasks[id] = [tokens, states]
    }

    /// Die Activity ist ohne die App zu Ende gegangen: weggewischt, vom
    /// System beendet oder per End-Push. Aufräumen und dem Relay sagen, dass
    /// es nicht mehr pushen soll; weggewischt heißt: erst im nächsten Turn
    /// wieder eine.
    private func lost(_ sessionID: String, activityID: String, state: ActivityState) {
        guard activities[sessionID]?.id == activityID else { return }
        print("[Activity] \(sessionID) ist \(state == .dismissed ? "weggewischt" : "beendet")")
        dismissed.insert(sessionID)
        forget(sessionID)
        activities[sessionID] = nil
        Task { try? await self.client.unregisterActivity(for: sessionID) }
    }

    private func end(_ sessionID: String) {
        print("[Activity] beende \(sessionID)")
        forget(sessionID)
        guard let activity = activities.removeValue(forKey: sessionID) else { return }
        // Wie in start(): der Compiler weiß nicht, dass `Activity`
        // Sendable ist; auch hier fasst sie nur der MainActor an.
        nonisolated(unsafe) let ending = activity
        Task { await ending.end(nil, dismissalPolicy: .immediate) }
        Task { try? await self.client.unregisterActivity(for: sessionID) }
    }

    private func forget(_ sessionID: String) {
        for t in watchTasks[sessionID] ?? [] { t.cancel() }
        watchTasks[sessionID] = nil
        latestTokens[sessionID] = nil
        handles[sessionID] = nil
        enrolled.remove(sessionID)
    }

    /// Bringt das Handle zu einem Token ans Relay: am Gateway (Art
    /// „activity“) nur für ein neues Token, sonst das gemerkte Handle.
    /// Scheitert es, holt `retryIfPossible` es nach.
    private func noteToken(_ token: Data, for sessionID: String) async {
        guard activities[sessionID] != nil else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: Activity weg")
            return
        }
        latestTokens[sessionID] = token
        let cached = handles[sessionID].flatMap { $0.token == token ? $0.handle : nil }
        if cached != nil && enrolled.contains(sessionID) { return }
        guard client.state.isReady else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: Verbindung nicht bereit")
            return
        }
        guard let gatewayURL = client.pushGatewayURL else {
            print("[Activity] Token für \(sessionID) nicht gemeldet: keine Gateway-URL")
            return
        }
        do {
            let handle: PushHandle
            if let cached {
                handle = cached
            } else {
                // Dasselbe APNs-Ziel wie der Geräte-Push (PushCoordinator).
                let gateway = PushGateway(baseURL: gatewayURL,
                                          app: PushCoordinator.bundleID,
                                          version: PushCoordinator.appVersion)
                handle = try await gateway.register(token: token,
                                                    environment: PushCoordinator.environment,
                                                    kind: .activity)
                guard latestTokens[sessionID] == token else { return }
                handles[sessionID] = (token, handle)
            }
            try await client.registerActivity(handle: handle, for: sessionID)
            guard latestTokens[sessionID] == token else { return }
            enrolled.insert(sessionID)
            print("[Activity] Token gemeldet für \(sessionID)\(cached != nil ? " (erneut)" : "")")
        } catch {
            // Gateway oder Relay nicht erreichbar/ablehnend: beim nächsten
            // Mal erneut versuchen.
            print("[Activity] Melden für \(sessionID) fehlgeschlagen: \(error)")
        }
    }
}
