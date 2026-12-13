import Foundation
import PiKit
import UserNotifications

/// Schreibt die Mitteilung zu einem Push vom Gateway (docs/design.md im
/// PiRC-Repo, Abschnitt 12, Schritt 13): Der Push trägt nur einen festen Text.
/// Hier meldet sich das Telefon mit dem Nur-Lese-Schlüssel beim Relay an,
/// liest die Sessionliste und ersetzt den Text durch die neue Notice (fertig,
/// Fehler, Frage). Mehrere Sessions mit Neuem: je eine Mitteilung. Findet es
/// nichts oder erreicht das Relay nicht, bleibt der feste Text; Tippen
/// öffnet dann nur die App.
///
/// Gleiches Format wie `BackgroundKeeper.post` in der App: `userInfo["session"]`
/// öffnet beim Tippen die Session, die Kategorie erlaubt das Antworten.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    /// Wie `NotificationRouter.replyCategory` in der App.
    static let replyCategory = "pi.reply"

    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        // Push-Mitteilungen abgeschaltet (Einstellungen): still zustellen —
        // kein Alert, kein Ton, kein Badge — und nicht erst nach dem Relay
        // schauen. Der Push kommt an, aber es wird nichts angezeigt.
        guard PiSettings.arePushNotificationsEnabled(in: UserDefaults(suiteName: ShareInbox.appGroup)) else {
            content.title = ""
            content.body = ""
            content.sound = nil
            content.badge = nil
            contentHandler(content)
            return
        }
        // Der feste Text des Gateways ist englisch; bleibt er, dann so.
        content.title = "pi"
        content.body = "Eine Session braucht dich."
        lock.withLock {
            self.contentHandler = contentHandler
            self.content = content
        }
        // Nur diese Aufgabe ändert den Inhalt; abgegeben wird er erst danach
        // (oder bei Zeitablauf, dann gilt, was bis dahin drinsteht).
        nonisolated(unsafe) let target = content
        work = Task {
            await Self.fill(target)
            self.deliver()
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        deliver()
    }

    /// Gibt die Mitteilung genau einmal ab.
    private func deliver() {
        let (handler, content) = lock.withLock {
            defer { contentHandler = nil }
            return (contentHandler, self.content)
        }
        if let handler, let content { handler(content) }
    }

    private static func fill(_ content: UNMutableNotificationContent) async {
        guard let store = NoticeShareStore.shared() else { return }
        let share = store.load()
        guard let relay = share.relay, let seed = share.readKey,
              let key = try? DeviceKey(rawRepresentation: seed) else { return }
        let sessions: [SessionInfo]
        do {
            sessions = try await NoticeFetch.sessions(relay: relay, key: key, timeout: .seconds(20))
        } catch {
            return
        }
        // Neu laden: die App kann inzwischen Gesehenes geschrieben haben.
        let (alerts, shown) = NoticeNews.news(store.load().shown, sessions, now: ShownNotices.now)
        try? store.update { $0.shown = shown }
        guard let first = alerts.first else { return }

        let center = UNUserNotificationCenter.current()
        // Eine Mitteilung je Session: die ältere derselben Session geht.
        let sessionIDs = Set(alerts.map(\.sessionID))
        let earlier = await center.deliveredNotifications()
            .filter { ($0.request.content.userInfo["session"] as? String).map(sessionIDs.contains) ?? false }
            .map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: earlier)

        apply(first, to: content)
        for alert in alerts.dropFirst() {
            let extra = UNMutableNotificationContent()
            extra.sound = .default
            apply(alert, to: extra)
            try? await center.add(UNNotificationRequest(identifier: alert.identifier, content: extra, trigger: nil))
        }
    }

    private static func apply(_ alert: BackgroundWatch.Alert, to content: UNMutableNotificationContent) {
        content.title = alert.title
        content.body = alert.body
        content.userInfo = ["session": alert.sessionID]
        content.threadIdentifier = alert.sessionID
        content.categoryIdentifier = alert.replyable ? replyCategory : ""
    }
}
