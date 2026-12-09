import PiKit
import SwiftUI

/// Ein Fragebogen-Aufruf im Verlauf. Offen nur ein Hinweis, denn
/// beantwortet wird im Kasten über dem Eingabefeld (QuestionCard); danach
/// die Fragen mit ihren Optionen und der gewählten markiert. Was wann
/// sichtbar ist, entscheidet `QuestionnaireState` (PiKit, getestet).
struct QuestionnaireToolView: View {
    let call: QuestionnaireCall
    let state: QuestionnaireState
    /// Dauer des fertigen Aufrufs, wie pi sie meldet.
    var durationMs: UInt32?
    let start: Date

    var body: some View {
        let answers = state.answers
        VStack(alignment: .leading, spacing: 10) {
            header
            if state.showsQuestions {
                ForEach(Array(call.questions.enumerated()), id: \.offset) { i, question in
                    questionView(question, answer: i < answers.count ? answers[i] : nil)
                }
            }
            footer
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: .rect(cornerRadius: 10))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label("Fragebogen", systemImage: "questionmark.bubble")
                .font(.footnote.bold())
            Spacer(minLength: 0)
            if state == .waiting {
                RunningClock(start: start)
            } else if let durationMs {
                Text(ToolView.took(durationMs)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func questionView(_ question: QuestionnaireCall.Question, answer: QuestionnaireCall.Answer?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if call.questions.count > 1 {
                Text(question.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !question.prompt.isEmpty {
                Text(question.prompt).font(.footnote.weight(.medium))
            }
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                let chosen = Self.isChosen(index, in: answer)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : (question.multiSelect ? "square" : "circle"))
                        .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.label).font(.footnote).fontWeight(chosen ? .semibold : .regular)
                        if !option.detail.isEmpty {
                            Text(option.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if case .text(let own) = answer {
                Label(own, systemImage: "pencil")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
    }

    static func isChosen(_ index: Int, in answer: QuestionnaireCall.Answer?) -> Bool {
        if case .options(let picked) = answer { picked.contains(index) } else { false }
    }

    @ViewBuilder private var footer: some View {
        switch state {
        case .waiting:
            let count = call.questions.count
            Label(count == 1 ? "Wartet auf deine Antwort – unten über dem Eingabefeld"
                             : "\(count) Fragen warten auf deine Antwort – unten über dem Eingabefeld",
                  systemImage: "hourglass")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .answered:
            EmptyView()
        case .cancelled:
            Label("Abgebrochen", systemImage: "xmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(4)
        case .unparsed(let text):
            // Ergebnis in unbekanntem Format (z. B. ask_user_question): wie es ist.
            if !text.isEmpty {
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
