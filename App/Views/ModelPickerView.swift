import PiKit
import SwiftUI

/// Die Modelle, die pi gerade nutzen kann.
struct ModelPickerView: View {
    let sessionID: String
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ModelChoice] = []
    @State private var current: ModelRef?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            ForEach(groupedProviders, id: \.self) { provider in
                Section(provider) {
                    ForEach(models.filter { $0.model.provider == provider }) { choice in
                        Button {
                            select(choice.model)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(choice.model.displayName)
                                    Text(details(choice)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if choice.model.provider == current?.provider && choice.model.id == current?.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .overlay { if loading { ProgressView() } }
        .navigationTitle("Modell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
        }
        .task { await load() }
    }

    private var groupedProviders: [String] {
        var seen: [String] = []
        for m in models where !seen.contains(m.model.provider) { seen.append(m.model.provider) }
        return seen
    }

    private func details(_ m: ModelChoice) -> String {
        var parts = [m.model.id]
        if m.contextWindow > 0 { parts.append("\(m.contextWindow / 1000)k Kontext") }
        if m.reasoning { parts.append("Thinking") }
        if m.images { parts.append("Bilder") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        defer { loading = false }
        do {
            (models, current) = try await client.models(sessionID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func select(_ model: ModelRef) {
        Task {
            do {
                try await client.setModel(model, for: sessionID)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
