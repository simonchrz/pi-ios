import PiKit
import SwiftUI

/// Der Aufklapp-Zustand eines Verlaufs (`Expansion`), für die Zeilen per
/// Environment. Ohne Speicher (Render-Tests, Vorschauen) bleibt jede Zeile
/// bei ihrem eigenen `@State`.
@MainActor @Observable
final class ExpansionStore {
    var state = Expansion()
}

extension EnvironmentValues {
    @Entry var expansionStore: ExpansionStore?
}

/// Ob eine Zeile aufgeklappt ist: aus dem Speicher, wenn es einen gibt
/// und die Zeile einen Schlüssel hat, sonst aus ihrem eigenen Zustand.
@MainActor
func expansionBinding(store: ExpansionStore?, key: String?, local: Binding<Bool>) -> Binding<Bool> {
    guard let store, let key else { return local }
    return Binding(get: { store.state.isOpen(key) },
                   set: { store.state.set(key, open: $0) })
}
