import PiKit
import SwiftUI

/// Der sichtbare Teil eines gestreamten Textes und wie weit sein neuestes
/// Stück eingeblendet ist.
struct RevealedText: Equatable {
    var text: String
    /// Wo das neueste Stück beginnt (UTF-8-Länge des Textes davor).
    var freshUTF8: Int
    /// 0 bis 1; bei 1 ist alles ganz zu sehen.
    var opacity: Double

    /// Der Text vor dem neuesten Stück, solange es noch eingeblendet wird.
    var settledPrefix: Substring? {
        guard opacity < 1, freshUTF8 < text.utf8.count else { return nil }
        let utf8 = text.utf8
        return text[..<utf8.index(utf8.startIndex, offsetBy: freshUTF8)]
    }
}

/// Zeigt Text, der beim Streaming wächst, satzweise mit sanftem Einblenden
/// (Logik: `TextReveal`). Was beim Erscheinen schon da ist, steht sofort.
struct RevealingText<Content: View>: View {
    let text: String
    let streaming: Bool
    @ViewBuilder let content: (RevealedText) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var driver: Driver
    /// Alles aufgedeckt und eingeblendet; die Timeline ruht.
    @State private var settled = true

    init(text: String, streaming: Bool, @ViewBuilder content: @escaping (RevealedText) -> Content) {
        self.text = text
        self.streaming = streaming
        self.content = content
        _driver = State(initialValue: Driver(showing: text))
    }

    var body: some View {
        // Ruht, bis neuer Text kommt: Dann ist der Driver nicht mehr auf Stand.
        TimelineView(.animation(paused: settled && driver.reveal.isCaughtUp(with: text))) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let shown = driver.advance(in: text, at: now, streaming: streaming, fade: !reduceMotion)
            content(shown)
                .onChange(of: driver.reveal.isSettled(with: text, at: now), initial: true) { _, done in
                    settled = done
                }
        }
    }

    /// Hält den Fortschritt über Frames hinweg. Bewusst nicht beobachtet:
    /// Er ändert sich beim Zeichnen, und neu gezeichnet wird über die Timeline.
    @MainActor final class Driver {
        var reveal: TextReveal

        init(showing text: String) {
            reveal = TextReveal(showing: text)
        }

        func advance(in text: String, at now: TimeInterval, streaming: Bool, fade: Bool) -> RevealedText {
            let shown = String(reveal.advance(in: text, at: now, streaming: streaming))
            return RevealedText(text: shown, freshUTF8: reveal.freshUTF8,
                                opacity: fade ? reveal.fadeProgress(at: now) : 1)
        }
    }
}

/// Markiert in einem zusammengesetzten Text das Stück, das gerade erscheint.
struct FreshRun: TextAttribute {}

/// Zeichnet die mit `FreshRun` markierten Teile mit `opacity`, den Rest normal.
struct FadeInRenderer: TextRenderer {
    var opacity: Double

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if opacity < 1, run[FreshRun.self] != nil {
                    var faded = context
                    faded.opacity = opacity
                    faded.draw(run)
                } else {
                    context.draw(run)
                }
            }
        }
    }
}

extension Text {
    /// `settled` steht, `fresh` wird eingeblendet (mit `fadingIn`).
    init(settled: AttributedString, fresh: AttributedString) {
        self = Text("\(Text(settled))\(Text(fresh).customAttribute(FreshRun()))")
    }
}

extension View {
    func fadingIn(_ opacity: Double) -> some View {
        textRenderer(FadeInRenderer(opacity: opacity))
    }
}
