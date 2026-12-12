import SwiftUI
import WidgetKit

/// Einstieg der Widget-Extension: nur die Live Activity, kein
/// Static-Widget. Hinweis: `Widget` und `WidgetBundle` kommen im aktuellen
/// SDK aus SwiftUI, WidgetKit erweitert sie nur — ohne `import SwiftUI`
/// meld der Compiler „cannot find type 'WidgetBundle'".
@main
struct PiLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        PiActivityWidget()
    }
}