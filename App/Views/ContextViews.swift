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

/// Während pi kompaktiert: vergangene Zeit und, sobald eine Schätzung da ist,
/// Restzeit und ein Balken (`CompactionTimes`). pi meldet keinen echten
/// Fortschritt; der Balken bleibt kurz vor dem Ende stehen, bis pi fertig ist.
struct CompactionStatus: View {
    let sessionID: String
    @Environment(CompactionTimes.self) private var times

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let progress = times.progress(sessionID, now: context.date)
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Kontext wird kompaktiert…")
                    if let progress {
                        Spacer(minLength: 4)
                        Text(progress.label)
                            .monospacedDigit()
                            .foregroundStyle(progress.overdue ? .orange : .secondary)
                    }
                }
                if let fraction = progress?.fraction {
                    ProgressView(value: fraction)
                        .tint(progress?.overdue == true ? .orange : .accentColor)
                        .animation(.linear(duration: 1), value: fraction)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }
}
