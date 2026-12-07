import PiKit
import SwiftUI

/// Zeigt Text, der beim Streaming wächst, gleichmäßig statt stoßweise
/// (Logik: `TextReveal`). Was beim Erscheinen schon da ist, steht sofort.
struct RevealingText<Content: View>: View {
    let text: String
    let streaming: Bool
    @ViewBuilder let content: (String) -> Content

    @State private var driver: Driver
    /// Der sichtbare Text hat den empfangenen eingeholt; die Timeline ruht.
    @State private var caughtUp = true

    init(text: String, streaming: Bool, @ViewBuilder content: @escaping (String) -> Content) {
        self.text = text
        self.streaming = streaming
        self.content = content
        _driver = State(initialValue: Driver(showing: text))
    }

    var body: some View {
        // Ruht, bis neuer Text kommt: Dann ist der Driver nicht mehr auf Stand.
        TimelineView(.animation(paused: caughtUp && driver.reveal.isCaughtUp(with: text))) { context in
            let shown = driver.advance(in: text, at: context.date, streaming: streaming)
            content(shown)
                .onChange(of: shown.utf8.count >= text.utf8.count, initial: true) { _, done in
                    caughtUp = done
                }
        }
    }

    /// Hält den Fortschritt über Frames hinweg. Bewusst nicht beobachtet:
    /// Er ändert sich beim Zeichnen, und neu gezeichnet wird über die Timeline.
    @MainActor final class Driver {
        var reveal: TextReveal
        private var last: Date?

        init(showing text: String) {
            reveal = TextReveal(showing: text)
        }

        func advance(in text: String, at date: Date, streaming: Bool) -> String {
            // Nach einer Pause zählt der erste Frame wie ein gewöhnlicher.
            let dt = last.map { date.timeIntervalSince($0) } ?? TextReveal.maxFrame
            last = date
            return String(reveal.advance(in: text, by: dt, streaming: streaming))
        }
    }
}
