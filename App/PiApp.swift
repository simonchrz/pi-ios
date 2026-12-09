import PiKit
import SwiftUI
import UIKit
import UserNotifications

@main
struct PiApp: App {
    /// Nur für die Kurzbefehle am App-Icon (`QuickActionRouter`).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var client: PiClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var background: BackgroundKeeper
    @State private var router: NotificationRouter
    @State private var drafts = DraftStore(defaults: .standard)
    @State private var readMarks: ReadMarks
    /// Wie lange das Kompaktieren dauert: Countdown im Chat.
    @State private var compactionTimes = CompactionTimes(defaults: .standard)
    /// Meldet Netzwechsel: zurück im WLAN sofort verbinden, ohne ruhen.
    @State private var network: NetworkMonitor

    init() {
        let client = PiClient(deviceLabel: UIDevice.current.name, historyCache: FileHistoryCache())
        let readMarks = ReadMarks(defaults: .standard)
        let background = BackgroundKeeper(marks: readMarks)
        let router = NotificationRouter(client: client, background: background)
        // Vor dem Ende des Starts: Eine Mitteilung kann die App gerade erst
        // geweckt haben (Antworten).
        router.install()
        let network = NetworkMonitor()
        network.start { path in client.networkChanged(path) }
        _network = State(initialValue: network)
        _readMarks = State(initialValue: readMarks)
        _client = State(initialValue: client)
        _background = State(initialValue: background)
        _router = State(initialValue: router)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .environment(router)
                .environment(drafts)
                .environment(readMarks)
                .environment(compactionTimes)
                // Anfang und Ende jedes Kompaktierens, auch in Sessions,
                // die gerade nicht offen sind.
                .onChange(of: client.sessions.values.map(\.info), initial: true) { _, infos in
                    if client.state.isReady { compactionTimes.update(infos) }
                }
                .onChange(of: client.state.isReady) { _, ready in
                    if !ready { compactionTimes.interrupted() }
                }
                // Entkoppelt führen die Kurzbefehle am App-Icon ins Leere.
                .onChange(of: client.isPaired, initial: true) { _, paired in
                    if !paired { QuickActionRouter.shared.publish([]) }
                }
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
                drafts.save()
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
    /// Für die Zahl am App-Icon, die eine Mitteilung mitbringt.
    private let marks: ReadMarks

    init(marks: ReadMarks) {
        self.marks = marks
    }

    /// So lange gilt pi nach einer Antwort aus einer Mitteilung als
    /// arbeitend, auch wenn die Ankündigung das noch nicht sagt.
    static let startGrace: Duration = .seconds(3)

    /// `startingWork`: Gerade wurde ein Prompt gesendet; dranbleiben, auch
    /// wenn pi noch nicht als arbeitend angekündigt ist.
    func start(_ client: PiClient, startingWork: Bool = false) {
        stop()
        let initial = client.sessions.values.map(\.info)
        guard client.state.isReady, startingWork || BackgroundWatch.worthStaying(initial) else {
            client.disconnect()
            return
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "pi arbeitet") { [weak self] in
            // iOS nimmt die Zeit zurück: sauber trennen.
            MainActor.assumeIsolated { self?.finish(client) }
        }
        let marks = marks
        watcher = Task { [weak self] in
            var watch = BackgroundWatch(sessions: initial)
            let started = ContinuousClock.now
            let deadline = started + Self.maxStay
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: Self.pollInterval)
                if Task.isCancelled { return }
                let infos = client.sessions.values.map(\.info)
                for alert in watch.alerts(for: infos) { Self.post(alert, badge: marks.unreadCount(infos)) }
                let grace = startingWork && ContinuousClock.now < started + Self.startGrace
                if !client.state.isReady || !(grace || BackgroundWatch.worthStaying(infos)) { break }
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
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// `badge`: die Zahl ungelesener Sessions fürs App-Icon.
    static func post(_ alert: BackgroundWatch.Alert, badge: Int? = nil) {
        let content = UNMutableNotificationContent()
        if let badge { content.badge = NSNumber(value: badge) }
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.sessionID
        content.userInfo = ["session": alert.sessionID]
        if alert.replyable { content.categoryIdentifier = NotificationRouter.replyCategory }
        let request = UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

/// Was aus einer Mitteilung kommt: Tippen öffnet ihre Session
/// (`pendingSession`, die Liste wechselt dorthin), "Antworten" schickt den
/// Text als Prompt, auch wenn die App dafür erst aufwacht.
@MainActor
@Observable
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let replyCategory = "pi.reply"
    static let replyAction = "pi.reply.send"
    /// So lange darf das Senden einer Antwort samt Verbinden dauern.
    static let replyTimeout: Duration = .seconds(20)

    /// Die Session, die eine angetippte Mitteilung öffnen will.
    var pendingSession: String?

    private let client: PiClient
    private let background: BackgroundKeeper

    init(client: PiClient, background: BackgroundKeeper) {
        self.client = client
        self.background = background
        super.init()
    }

    func install() {
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: "Antworten", options: [],
                                                  textInputButtonTitle: "Senden",
                                                  textInputPlaceholder: "Nachricht an pi")
        let category = UNNotificationCategory(identifier: Self.replyCategory, actions: [reply],
                                              intentIdentifiers: [], options: [])
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([category])
        center.delegate = self
    }

    // Bewusst die Varianten mit Completion-Handler, nicht `async`: Für eine
    // async-Variante ruft der von Swift erzeugte Objective-C-Thunk den
    // Handler aus einem Task im Cooperative Pool auf. UIKit verlangt dafür
    // aber den Main Thread und bricht sonst mit SIGABRT ab (Absturz beim
    // Antippen einer Mitteilung, 09.12.). `scripts/check-delegates.sh`
    // hält das fest.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        guard let session = content.userInfo["session"] as? String else {
            completionHandler()
            return
        }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        Self.runOnMain({ await self.handle(session: session, action: action, text: text) },
                       then: completionHandler)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Im Vordergrund zeigt die App selbst, was passiert (Liste, Haptik).
        completionHandler([])
    }

    /// Führt `work` auf dem MainActor aus und ruft danach `completion` dort
    /// auf, egal von welchem Thread aus gestartet: Completion-Handler von
    /// UIKit und UserNotifications gehören auf den Main Thread.
    nonisolated static func runOnMain(_ work: @escaping @MainActor @Sendable () async -> Void,
                                      then completion: @escaping () -> Void) {
        // Der Handler aus Objective-C ist nicht als Sendable markiert; er
        // wird nur auf dem MainActor aufgerufen, genau einmal.
        nonisolated(unsafe) let completion = completion
        Task { @MainActor in
            await work()
            completion()
        }
    }

    private func handle(session: String, action: String, text: String?) async {
        switch action {
        case Self.replyAction:
            let message = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !message.isEmpty else { return }
            await reply(message, to: session)
        case UNNotificationDefaultActionIdentifier:
            pendingSession = session
        default:
            break
        }
    }

    private func reply(_ text: String, to session: String) async {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Antwort an pi")
        defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        client.connect()
        do {
            try await client.promptWhenConnected(text, to: session, timeout: Self.replyTimeout)
        } catch {
            BackgroundKeeper.post(BackgroundWatch.Alert(
                sessionID: session, identifier: "reply-failed-\(UUID().uuidString)",
                title: "Antwort nicht gesendet", body: error.localizedDescription, replyable: true))
            return
        }
        // Im Hintergrund wie beim Verlassen der App dranbleiben und melden,
        // wenn pi mit der Antwort fertig ist.
        if UIApplication.shared.applicationState != .active {
            background.start(client, startingWork: true)
        }
    }
}
