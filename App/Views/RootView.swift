import PiKit
import SwiftUI

struct RootView: View {
    @Environment(PiClient.self) private var client

    var body: some View {
        if client.isPaired {
            SessionsView()
        } else {
            NavigationStack { PairView() }
        }
    }
}
