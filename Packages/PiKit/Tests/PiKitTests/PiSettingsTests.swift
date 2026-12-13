import Foundation
import Testing
@testable import PiKit

@MainActor
@Suite struct PiSettingsTests {
    private func defaults() -> UserDefaults {
        let name = "PiSettingsTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test("Von Haus aus sind alle drei Hinweise an")
    func allesAn() {
        let s = PiSettings(defaults: defaults())
        #expect(s.liveActivityEnabled)
        #expect(s.inAppNotificationsEnabled)
        #expect(s.pushNotificationsEnabled)
    }

    @Test("Ohne Defaults (wie im Test) nichts zu speichern, aber an")
    func ohneDefaults() {
        let s = PiSettings()
        #expect(s.liveActivityEnabled)
        s.liveActivityEnabled = false
        #expect(!s.liveActivityEnabled)
    }

    @Test("Geschaltetes überlebt den Neustart")
    func überlebtNeustart() {
        let d = defaults()
        let s = PiSettings(defaults: d)
        s.liveActivityEnabled = false
        s.inAppNotificationsEnabled = false
        // pushNotificationsEnabled bleibt unangetastet an.
        let again = PiSettings(defaults: d)
        #expect(!again.liveActivityEnabled)
        #expect(!again.inAppNotificationsEnabled)
        #expect(again.pushNotificationsEnabled)
    }

    @Test("Push-Helfer liest den App-Group-Schlüssel; nil heißt an")
    func pushHelfer() {
        let d = defaults()
        #expect(PiSettings.arePushNotificationsEnabled(in: d))
        d.set(false, forKey: PiSettings.pushNotificationsKey)
        #expect(!PiSettings.arePushNotificationsEnabled(in: d))
        #expect(PiSettings.arePushNotificationsEnabled(in: nil))
    }
}