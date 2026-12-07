import PiKit
import SwiftUI

/// Eine Frage, die pi im Terminal zeigt (Auswahl, Bestätigung, Eingabe,
/// Fragebogen).
struct QuestionCard: View {
    let question: SessionQuestion
    let sessionID: String
    let onError: (String) -> Void
    var focus: FocusState<ChatFocus?>.Binding
    @Environment(PiClient.self) private var client
    @State private var input = ""
    @State private var busy = false
    /// Auswahl je Fragebogen-Frage, in der Reihenfolge der Fragen.
    @State private var picked: [Set<Int>] = []
    /// Die eigene Antwort je Fragebogen-Frage.
    @State private var ownText: [String] = []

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
        .onAppear { resetAnswersIfNeeded() }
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
        case .questionnaire:
            questionnaire
            Button("Antworten senden") { answer(.questionnaire(replies)) }
                .buttonStyle(.borderedProminent)
                .disabled(!questionnaireComplete)
            dismiss
        default:
            dismiss
        }
    }

    // MARK: Fragebogen

    @ViewBuilder private var questionnaire: some View {
        ForEach(question.items) { item in
            VStack(alignment: .leading, spacing: 6) {
                if !item.header.isEmpty {
                    Text(item.header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(item.question).font(.footnote.weight(.medium))
                if item.multiSelect {
                    Text("Mehrere Antworten möglich.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(item.options.enumerated()), id: \.offset) { index, option in
                    Button {
                        toggle(item, index)
                    } label: {
                        optionRow(option, selected: pickedOptions(item.id).contains(index), multi: item.multiSelect)
                    }
                    .buttonStyle(.plain)
                }
                TextField("Eigene Antwort", text: ownTextBinding(item.id))
                    .textFieldStyle(.roundedBorder)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.5), in: .rect(cornerRadius: 10))
        }
    }

    private func optionRow(_ option: QuestionnaireOptionInfo, selected: Bool, multi: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: selected ? (multi ? "checkmark.square.fill" : "largecircle.fill.circle")
                                       : (multi ? "square" : "circle"))
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(option.label).font(.footnote)
                if !option.detail.isEmpty {
                    Text(option.detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }

    /// Ob jede Frage eine Antwort hat: Optionen oder eigener Text.
    private var questionnaireComplete: Bool {
        !question.items.isEmpty && question.items.allSatisfy { item in
            !pickedOptions(item.id).isEmpty || !ownText(item.id).isEmpty
        }
    }

    private var replies: [QuestionnaireReply] {
        question.items.map { item in
            QuestionnaireReply(options: pickedOptions(item.id).sorted(),
                               text: ownText(item.id),
                               note: "")
        }
    }

    private func pickedOptions(_ index: Int) -> Set<Int> {
        index < picked.count ? picked[index] : []
    }

    private func ownText(_ index: Int) -> String {
        index < ownText.count ? ownText[index] : ""
    }

    private func ownTextBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { ownText(index) },
            set: { if ownText.indices.contains(index) { ownText[index] = $0 } }
        )
    }

    private func toggle(_ item: QuestionnaireItemInfo, _ option: Int) {
        resetAnswersIfNeeded()
        guard item.id < picked.count else { return }
        if picked[item.id].contains(option) {
            picked[item.id].remove(option)
        } else if item.multiSelect {
            picked[item.id].insert(option)
        } else {
            picked[item.id] = [option]
        }
    }

    private func resetAnswersIfNeeded() {
        guard picked.count != question.items.count || ownText.count != question.items.count else { return }
        picked = Array(repeating: Set<Int>(), count: question.items.count)
        ownText = Array(repeating: "", count: question.items.count)
    }

    // MARK: Antworten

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