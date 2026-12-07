import PiKit
import SwiftUI

/// Durchsucht die bekannten Ordner eines Rechners: die, in denen pi schon
/// lief, und ihre Elternordner.
struct FolderBrowser: View {
    let roots: [FolderNode]
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if roots.count == 1, let only = roots.first {
                    FolderLevel(node: only, onPick: onPick)
                } else {
                    List(roots) { root in
                        NavigationLink(value: root) { FolderRow(node: root) }
                    }
                    .navigationTitle("Ordner")
                }
            }
            .navigationDestination(for: FolderNode.self) { node in
                FolderLevel(node: node, onPick: onPick)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
        }
    }
}

/// Eine Ebene: diesen Ordner wählen oder in einen Unterordner gehen.
private struct FolderLevel: View {
    let node: FolderNode
    let onPick: (String) -> Void

    var body: some View {
        List {
            Section {
                Button {
                    onPick(node.path)
                } label: {
                    Label("Diesen Ordner wählen", systemImage: "checkmark.circle")
                }
            } footer: {
                Text(node.displayPath).font(.caption.monospaced())
            }
            if !node.children.isEmpty {
                Section("Unterordner") {
                    ForEach(node.children) { child in
                        if child.children.isEmpty {
                            // Ohne bekannte Unterordner: gleich wählen.
                            Button { onPick(child.path) } label: { FolderRow(node: child) }
                                .foregroundStyle(.primary)
                        } else {
                            NavigationLink(value: child) { FolderRow(node: child) }
                        }
                    }
                }
            }
        }
        .navigationTitle(node.name)
    }
}

private struct FolderRow: View {
    let node: FolderNode

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: node.hadSessions ? "folder.fill" : "folder")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name)
                if node.hadSessions, let last = node.lastUsed {
                    Text("pi lief hier · \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                } else if node.hadSessions {
                    Text("pi lief hier").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
