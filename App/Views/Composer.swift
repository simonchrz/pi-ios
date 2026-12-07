import PiKit
import SwiftUI

/// Eingabe für Prompts. Läuft pi gerade, wird der Prompt nach dem Turn
/// ausgeführt; über das Menü des Senden-Knopfs unterbricht er stattdessen.
struct Composer: View {
    let sessionID: String
    let working: Bool
    let onError: (String) -> Void
    /// Gehört dem Chat, damit ein Tipp in den Verlauf die Tastatur schließt.
    var focus: FocusState<ChatFocus?>.Binding
    @Environment(PiClient.self) private var client
    @State private var text = ""
    @State private var sending = false

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending && client.state.isReady
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(working ? "Nachricht für danach…" : "Nachricht an pi…", text: $text, axis: .vertical)
                .lineLimit(1...8)
                .focused(focus, equals: .composer)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.background, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))

            if working {
                Button {
                    Task {
                        do { try await client.abort(sessionID) } catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 30))
                }
                .tint(.red)
                .accessibilityLabel("Stoppen")
            }

            Button { send(.followUp) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .disabled(!canSend)
            .accessibilityLabel("Senden")
            .contextMenu {
                if working {
                    Button("Sofort senden (unterbricht)", systemImage: "bolt") { send(.steer) }
                    Button("Nach dem Turn senden", systemImage: "clock") { send(.followUp) }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func send(_ delivery: PiClient.Delivery) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        text = ""
        sending = true
        Task {
            defer { sending = false }
            do {
                try await client.prompt(prompt, to: sessionID, delivery: delivery)
            } catch {
                // Den Text zurückgeben, damit nichts verloren geht.
                if text.isEmpty { text = prompt }
                onError(error.localizedDescription)
            }
        }
    }
}
