import PiKit
import SwiftUI

extension ContextLevel {
    var tint: Color {
        switch self {
        case .normal: .secondary
        case .high: .orange
        case .critical: .red
        }
    }
}

/// Füllstand des Kontextfensters im Chat-Kopf: schmaler Balken und Prozent,
/// ab `ContextLevel.high` in Warnfarbe.
struct ContextMeter: View {
    let use: Double

    private static let width: CGFloat = 28

    var body: some View {
        let level = ContextLevel(use: use)
        let percent = Int((use * 100).rounded())
        HStack(spacing: 4) {
            Capsule()
                .fill(.quaternary)
                .frame(width: Self.width, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(level.tint)
                        .frame(width: Self.width * min(1, max(0, use)), height: 4)
                }
            Text("\(percent) %")
                .monospacedDigit()
                .foregroundStyle(level.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Kontext zu \(percent) Prozent belegt")
    }
}

/// Hinweis über dem Eingabefeld, wenn der Kontext fast voll ist (wann:
/// `ContextHint`), mit Kompaktieren und „Später“.
struct ContextBanner: View {
    let use: Double
    let working: Bool
    let onCompact: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let level = ContextLevel(use: use)
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .foregroundStyle(level.tint)
            Text("Kontext zu \(Int((use * 100).rounded())) % voll")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Später", action: onDismiss)
            Button("Kompaktieren", action: onCompact)
                .buttonStyle(.borderedProminent)
                .tint(level.tint)
                .controlSize(.small)
                // Während eines Turns nimmt pi kein Kompaktieren an.
                .disabled(working)
        }
        .font(.footnote)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .transition(.opacity)
    }
}
