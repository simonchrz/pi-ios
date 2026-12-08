import PiKit
import SwiftUI
import UIKit
import UserNotifications

@main
struct PiApp: App {
    @State private var client = PiClient(deviceLabel: UIDevice.current.name, historyCache: FileHistoryCache())
    @Environment(\.scenePhase) private var scenePhase
    @State private var background = BackgroundKeeper()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .onOpenURL { url in
                    // Ein gescannter QR-Code mit pirc://join öffnet die App direkt.
                    if let link = JoinLink(link: url.absoluteString) {
                        try? client.pair(with: link)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // iOS hält im Hintergrund keine Verbindung offen: Arbeitet pi noch,
            // bleibt sie kurz offen und meldet, was fertig wird, sonst wird
            // sofort getrennt. Beim Zurückkommen gleich neu verbinden statt
            // auf den Backoff zu warten.
            switch phase {
            case .active:
                background.stop()
                client.connect()
                if client.isPaired { BackgroundKeeper.requestPermission() }
            case .background:
                background.start(client)
            default: break
            }
        }
    }
}

/// Hält die Verbindung nach dem Wechsel in den Hintergrund offen, solange pi
/// noch arbeitet (höchstens `maxStay`, iOS gibt etwa 30 s), und macht aus
/// neuen Notices lokale Mitteilungen. Entscheidungen: `BackgroundWatch`.
@MainActor
final class BackgroundKeeper {
    static let maxStay: Duration = .seconds(25)
    static let pollInterval: Duration = .milliseconds(500)

    private var task: UIBackgroundTaskIdentifier = .invalid
    private var watcher: Task<Void, Never>?

    func start(_ client: PiClient) {
        stop()
        let initial = client.sessions.values.map(\.info)
        guard client.state.isReady, BackgroundWatch.worthStaying(initial) else {
            client.disconnect()
            return
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "pi arbeitet") { [weak self] in
            // iOS nimmt die Zeit zurück: sauber trennen.
            MainActor.assumeIsolated { self?.finish(client) }
        }
        watcher = Task { [weak self] in
            var watch = BackgroundWatch(sessions: initial)
            let deadline = ContinuousClock.now + Self.maxStay
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: Self.pollInterval)
                if Task.isCancelled { return }
                let infos = client.sessions.values.map(\.info)
                for alert in watch.alerts(for: infos) { Self.post(alert) }
                if !client.state.isReady || !BackgroundWatch.worthStaying(infos) { break }
            }
            if Task.isCancelled { return }
            self?.finish(client)
        }
    }

    /// Zurück im Vordergrund: Die Verbindung bleibt, gemeldet wird nichts mehr.
    func stop() {
        watcher?.cancel()
        watcher = nil
        endTask()
    }

    private func finish(_ client: PiClient) {
        watcher?.cancel()
        watcher = nil
        client.disconnect()
        endTask()
    }

    private func endTask() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    /// Fragt einmal nach der Erlaubnis für Mitteilungen; danach fragt iOS
    /// nicht mehr, der Aufruf ist dann folgenlos.
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func post(_ alert: BackgroundWatch.Alert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.sessionID
        content.userInfo = ["session": alert.sessionID]
        let request = UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
