import PiKit
import SwiftUI

/// Wählt die Session, in deren Entwurf das Geteilte kommt. Gesendet wird
/// in der App: Dort liegt es im Eingabefeld der Session bereit.
struct ShareView: View {
    let sessions: [SharedSession]
    let loader: SharedContentLoader
    let onSave: (SharedItem) -> Void
    let onCancel: () -> Void

    @State private var content: SharedContent?
    @State private var selected: String?
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Geteilt") {
                    if let content {
                        summary(content)
                    } else {
                        ProgressView()
                    }
                    TextField("Dazu schreiben (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                }
                Section("An Session") {
                    if sessions.isEmpty {
                        Text("Keine Sessions bekannt. Öffne pi einmal, dann erscheinen sie hier.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sessions) { s in
                        Button {
                            selected = s.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.title).foregroundStyle(.primary)
                                    if !s.subtitle.isEmpty {
                                        Text(s.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selected == s.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                }
                Section {
                } footer: {
                    Text("Es landet als Entwurf in der Session. Öffne pi, um es zu senden.")
                }
            }
            .navigationTitle("An pi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ablegen") { save() }
                        .disabled(selected == nil || content == nil || (content?.isEmpty ?? true) && note.isEmpty)
                }
            }
        }
        .task {
            content = await loader.load()
            if sessions.count == 1 { selected = sessions.first?.id }
        }
    }

    @ViewBuilder
    private func summary(_ content: SharedContent) -> some View {
        if content.isEmpty {
            Text("Nichts, das pi annehmen könnte.").foregroundStyle(.secondary)
        }
        ForEach(Array(content.text.enumerated()), id: \.offset) { _, text in
            Text(text).lineLimit(3).font(.callout)
        }
        if !content.images.isEmpty {
            Label(content.images.count == 1 ? "1 Bild" : "\(content.images.count) Bilder", systemImage: "photo")
        }
        ForEach(Array(content.files.enumerated()), id: \.offset) { _, file in
            Label(file.name, systemImage: "doc")
        }
    }

    private func save() {
        guard let selected, let content else { return }
        let text = ([note] + content.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        onSave(SharedItem(session: selected, text: text, images: content.images, files: content.files))
    }
}
