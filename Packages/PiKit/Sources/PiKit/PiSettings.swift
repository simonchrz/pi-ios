import Foundation
import Observation

/// Welche Hinweise die App zeigt: Live Activity und die beiden Arten von
/// Mitteilungen. Liegt in den App-Group-UserDefaults (`ShareInbox.appGroup`),
/// damit die Notice-Extension — ein eigener Prozess — die Push-Einstellung
/// lesen kann. Wie `ReadMarks`: injectable `defaults` (nil = nichts speichern,
/// für Tests); ein nie geschriebener Schalter gilt als an.
@MainActor
@Observable
public final class PiSettings {
    /// Speicher-Schlüssel. `nonisolated`, damit die Notice-Extension (ohne
    /// MainActor) den Push-Schlüssel lesen kann.
    public nonisolated static let liveActivityKey = "settings.liveActivity"
    public nonisolated static let inAppNotificationsKey = "settings.inAppNotifications"
    public nonisolated static let pushNotificationsKey = "settings.pushNotifications"

    /// Live Activity — Dynamic Island und Sperrbildschirm — ein oder aus.
    public var liveActivityEnabled: Bool { didSet { persist() } }
    /// Lokale Mitteilungen, solange die App läuft oder kürzlich im
    /// Hintergrund war (siehe `BackgroundKeeper`).
    public var inAppNotificationsEnabled: Bool { didSet { persist() } }
    /// Push-Mitteilungen bei geschlossener App. Die Notice-Extension liest
    /// diesen Schalter und stellt die Mitteilung bei „aus" still zu.
    public var pushNotificationsEnabled: Bool { didSet { persist() } }

    @ObservationIgnored private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        liveActivityEnabled = Self.read(defaults, Self.liveActivityKey)
        inAppNotificationsEnabled = Self.read(defaults, Self.inAppNotificationsKey)
        pushNotificationsEnabled = Self.read(defaults, Self.pushNotificationsKey)
    }

    /// Liest den Push-Schalter für die Notice-Extension (eigener Prozess,
    /// kein MainActor): nil oder nie geschrieben heißt „an", damit ein
    /// ungeschalteter Wert nichts abschaltet.
    public nonisolated static func arePushNotificationsEnabled(in defaults: UserDefaults?) -> Bool {
        read(defaults, pushNotificationsKey)
    }

    /// Nie geschrieben (der Schalter war noch nie um) gilt als an.
    private nonisolated static func read(_ defaults: UserDefaults?, _ key: String) -> Bool {
        (defaults?.object(forKey: key) as? Bool) ?? true
    }

    private func persist() {
        defaults?.set(liveActivityEnabled, forKey: Self.liveActivityKey)
        defaults?.set(inAppNotificationsEnabled, forKey: Self.inAppNotificationsKey)
        defaults?.set(pushNotificationsEnabled, forKey: Self.pushNotificationsKey)
    }
}