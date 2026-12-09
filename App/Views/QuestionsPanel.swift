import SwiftUI

/// Der Bereich für offene Fragen über dem Composer: so hoch wie sein
/// Inhalt, höchstens `maxHeight`; darüber scrollt er selbst, damit lange
/// Fragebögen Verlauf und Composer nicht vom Bildschirm drücken.
///
/// Ohne Messung per State: Die frühere Fassung gab der ScrollView die
/// gemessene Höhe des Inhalts, die mit 0 startete. Kam die Messung nicht
/// an, blieb der Bereich 0 pt hoch und die Fragen unsichtbar.
struct QuestionsPanel<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxHeight: maxHeight)
    }
}
