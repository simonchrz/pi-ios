import PiKit
import SwiftUI

/// Eine Frage, die pi im Terminal zeigt (Auswahl, Bestätigung, Eingabe).
struct QuestionCard: View {
    let question: SessionQuestion
    let sessionID: String
    let onError: (String) -> Void
    var focus: FocusState<ChatFocus?>.Binding
    @Environment(PiClient.self) private var client
    @State private var input = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question.title.isEmpty ? "pi fragt" : question.title, systemImage: "questionmark.bubble")
                .font(.subheadline.bold())
            if !question.message.isEmpty {
                Text(question.message).font(.footnote)
            }
            if question.answerable {
                answers
            } else {
                Text("Diese Frage lässt sich nur im Terminal beantworten.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.top, 8)
        .disabled(busy)
    }

    @ViewBuilder private var answers: some View {
        switch question.kind {
        case .select:
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                Button(option) { answer(.option(index)) }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            dismiss
        case .confirm:
            HStack {
                Button("Ja") { answer(.confirmed(true)) }.buttonStyle(.borderedProminent)
                Button("Nein") { answer(.confirmed(false)) }.buttonStyle(.bordered)
            }
        case .input:
            HStack {
                TextField(question.placeholder.isEmpty ? "Antwort" : question.placeholder, text: $input)
                    .textFieldStyle(.roundedBorder)
                    .focused(focus, equals: .question(question.id))
                Button("Senden") { answer(.text(input)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(input.isEmpty)
            }
            dismiss
        default:
            dismiss
        }
    }

    private var dismiss: some View {
        Button("Abbrechen (stoppt den Turn)", role: .destructive) { answer(.dismissed) }
            .font(.footnote)
    }

    private func answer(_ value: PiClient.AnswerValue) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await client.answer(question.id, with: value, in: sessionID)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}
