import PiKit
import SwiftUI
import UIKit

@main
struct PiApp: App {
    @State private var client = PiClient(deviceLabel: UIDevice.current.name)
    @Environment(\.scenePhase) private var scenePhase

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
            // iOS hält im Hintergrund keine Verbindung offen; beim Zurückkommen
            // sofort neu verbinden statt auf den Backoff zu warten.
            switch phase {
            case .active: client.connect()
            case .background: client.disconnect()
            default: break
            }
        }
    }
}
