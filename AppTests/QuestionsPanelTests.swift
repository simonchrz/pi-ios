import SwiftUI
import Testing
import UIKit
@testable import pi

/// Der Fragebereich über dem Composer, im echten Fenster ausgelegt
/// (ScrollView und ViewThatFits brauchen echte Layout-Durchläufe).
@MainActor
@Suite struct QuestionsPanelTests {
    static let maxHeight: CGFloat = 340

    /// Höhe, die `view` am unteren Rand eines Telefon-Fensters bekommt,
    /// nach ein paar Layout-Durchläufen.
    static func laidOutHeight(_ view: some View) async throws -> CGFloat {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let box = HeightBox()
        let root = VStack(spacing: 0) {
            Color.clear
            view.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { box.height = $0 }
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        for _ in 0..<5 {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        window.isHidden = true
        return box.height
    }

    static func lines(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<n, id: \.self) { i in Text("Zeile \(i)").frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(12)
    }

    @Test func kurzerInhaltIstSichtbarUndNichtHoeher() async throws {
        let h = try await Self.laidOutHeight(QuestionsPanel(maxHeight: Self.maxHeight) { Self.lines(3) })
        #expect(h > 40)
        #expect(h < 200)
    }

    @Test func langerInhaltWirdGedeckelt() async throws {
        let h = try await Self.laidOutHeight(QuestionsPanel(maxHeight: Self.maxHeight) { Self.lines(60) })
        #expect(abs(h - Self.maxHeight) < 1)
    }

    /// Vergleich: die bisherige Fassung (gemessene Höhe per State).
    /// Nur Ausgabe, keine Erwartung – dient der Ursachensuche vom 09.12.
    @Test func bisherigeFassung() async throws {
        let short = try await Self.laidOutHeight(LegacyPanel { Self.lines(3) })
        let long = try await Self.laidOutHeight(LegacyPanel { Self.lines(60) })
        print("LEGACY-PANEL kurz=\(short) lang=\(long)")
    }
}

@MainActor private final class HeightBox {
    var height: CGFloat = -1
}

/// Die Fassung vor dem 09.12. aus ChatView, unverändert nachgebaut.
private struct LegacyPanel<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var questionsHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { geo in geo.size.height } action: { h in
                    questionsHeight = h
                }
        }
        .frame(height: min(questionsHeight, 340))
        .onDisappear { questionsHeight = 0 }
    }
}
