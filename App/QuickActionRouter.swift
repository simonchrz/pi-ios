import PiKit
import SwiftUI
import UIKit

/// Kurzbefehle am App-Icon (lange drücken). Die Liste (`QuickAction` in
/// PiKit) setzt die Sessionliste; ein angetippter Kurzbefehl landet in
/// `pending`, bis die Liste ihn ausführen kann (Session bekannt, Rechner da).
///
/// iOS meldet den Kurzbefehl dem Scene-Delegate, den SwiftUI sonst nicht
/// anbietet: daher der kleine App- und Scene-Delegate unten und ein
/// gemeinsamer Router statt Environment.
@MainActor
@Observable
final class QuickActionRouter {
    static let shared = QuickActionRouter()

    var pending: QuickAction.Target?

    /// Setzt die Kurzbefehle; unverändert wird nichts geschrieben.
    func publish(_ actions: [QuickAction]) {
        let items = actions.map { action in
            UIApplicationShortcutItem(
                type: action.type,
                localizedTitle: action.title,
                localizedSubtitle: action.subtitle,
                icon: UIApplicationShortcutIcon(systemImageName: Self.symbol(for: action.target)),
                userInfo: action.userInfo.mapValues { $0 as NSString })
        }
        let current = UIApplication.shared.shortcutItems ?? []
        guard !Self.same(current, items) else { return }
        UIApplication.shared.shortcutItems = items
    }

    /// Übernimmt einen angetippten Kurzbefehl; meldet, ob er von pi ist.
    @discardableResult
    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let target = QuickAction.target(type: item.type, userInfo: item.userInfo) else { return false }
        pending = target
        return true
    }

    private static func symbol(for target: QuickAction.Target) -> String {
        switch target {
        case .newAgent: "plus"
        case .session: "bubble.left.and.text.bubble.right"
        }
    }

    private static func same(_ a: [UIApplicationShortcutItem], _ b: [UIApplicationShortcutItem]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.type == y.type && x.localizedTitle == y.localizedTitle
                && x.localizedSubtitle == y.localizedSubtitle
                && (x.userInfo?[QuickAction.sessionKey] as? String) == (y.userInfo?[QuickAction.sessionKey] as? String)
        }
    }
}

/// Nur dafür da, iOS den Scene-Delegate für Kurzbefehle zu nennen — und
/// damit iOS das APNs-Gerätetoken an uns zurückgibt.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Von PiApp gesetzt; bekommt das APNs-Gerätetoken (auf dem MainActor).
    static var onDeviceToken: (@MainActor (Data) -> Void)?

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.onDeviceToken?(deviceToken)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        // Ohne APNs-Registrierung gibt es keinen Push; die App läuft normal
        // weiter — das Hintergrund-Fenster bleibt greifen (PushCoordinator
        // bekommt kein Handle).
    }
}

/// Kurzbefehle kommen beim Kaltstart mit den Verbindungsoptionen, sonst
/// über `windowScene(_:performActionFor:)`.
@MainActor
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let item = connectionOptions.shortcutItem else { return }
        QuickActionRouter.shared.handle(item)
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(QuickActionRouter.shared.handle(shortcutItem))
    }
}
