import PiKit
import SwiftUI

/// Ein Fragebogen-Aufruf im Verlauf. Offen nur ein Hinweis, denn
/// beantwortet wird im Kasten über dem Eingabefeld (QuestionCard); danach
/// die Fragen mit ihren Optionen und der gewählten markiert.
struct QuestionnaireToolView: View {
    let call: QuestionnaireCall
    let outcome: ToolOutcome?
    let start: Date

    var body: some View {
        let answers = outcome.map { call.answers(in: $0.text) } ?? []
        VStack(alignment: .leading, spacing: 10) {
            header
            // Offen steht der Fragebogen schon im Kasten über dem
            // Eingabefeld; hier nur der Hinweis, sonst wäre er doppelt da.
            if outcome != nil {
                ForEach(Array(call.questions.enumerated()), id: \.offset) { i, question in
                    questionView(question, answer: i < answers.count ? answers[i] : nil)
                }
            }
            footer(answers)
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
            if let ms = outcome?.durationMs {
                Text(ToolView.took(ms)).font(.caption2).foregroundStyle(.tertiary)
            } else if outcome == nil {
                RunningClock(start: start)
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

    @ViewBuilder private func footer(_ answers: [QuestionnaireCall.Answer?]) -> some View {
        if let outcome {
            if outcome.isError {
                Label(outcome.text.isEmpty ? "Fehlgeschlagen" : outcome.text, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(4)
            } else if QuestionnaireCall.isCancelled(outcome.text) {
                Label("Abgebrochen", systemImage: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if answers.allSatisfy({ $0 == nil }), !outcome.text.isEmpty {
                // Ergebnis in unbekanntem Format (z. B. ask_user_question): wie es ist.
                Text(outcome.text).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            let count = call.questions.count
            Label(count == 1 ? "Wartet auf deine Antwort – unten über dem Eingabefeld"
                             : "\(count) Fragen warten auf deine Antwort – unten über dem Eingabefeld",
                  systemImage: "hourglass")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
