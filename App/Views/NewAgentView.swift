import PiKit
import SwiftUI

/// Startet einen neuen pi auf einem Rechner: Ordner wählen, Name, Start.
struct NewAgentView: View {
    /// Mit der ID der neuen Session, sobald sie sich gemeldet hat.
    let onStarted: (String) -> Void
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss

    @State private var hostID: String?
    @State private var folders: [String] = []
    @State private var loadingFolders = false
    @State private var showAllFolders = false
    @State private var folder: String?
    @State private var otherPath = ""
    @State private var check: FolderCheck = .idle
    @State private var name = ""
    @State private var nameEdited = false
    @State private var starting = false
    @State private var error: String?

    enum FolderCheck: Equatable {
        case idle, checking, ok, failed(String)
    }

    /// So viele Ordner stehen sofort da, der Rest unter "Weitere".
    static let recentCount = 5

    private var hosts: [AgentHost] { client.agentHosts }
    private var host: AgentHost? { hosts.first { $0.id == hostID } ?? hosts.first { $0.canLaunch } ?? hosts.first }

    /// Der Ordner, in dem gestartet wird: gewählt, oder eingetippt und geprüft.
    private var chosenFolder: String? {
        if let folder { return folder }
        let typed = otherPath.trimmingCharacters(in: .whitespaces)
        return !typed.isEmpty && check == .ok ? typed : nil
    }

    var body: some View {
        Form {
            if hosts.count > 1 {
                Picker("Rechner", selection: Binding(get: { host?.id }, set: { hostID = $0 })) {
                    ForEach(hosts) { h in Text(h.name).tag(Optional(h.id)) }
                }
            }
            if let host {
                if host.canLaunch {
                    content(host)
                } else {
                    Section {
                        Label(host.unavailableReason.isEmpty
                              ? "Auf \(host.name) kann gerade kein Agent starten. Dafür muss dort pi in tmux oder herdr laufen, oder der Launcher eingeschaltet sein (/pirc launcher on)."
                              : host.unavailableReason,
                              systemImage: "exclamationmark.triangle")
                    }
                }
            } else {
                ContentUnavailableView("Kein Rechner verbunden", systemImage: "desktopcomputer",
                                       description: Text("Starte pi mit der PiRC-Extension auf dem Mac."))
            }
        }
        .navigationTitle("Neuer Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Abbrechen") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if starting {
                    ProgressView()
                } else {
                    Button("Starten") { start() }
                        .disabled(chosenFolder == nil || !(host?.canLaunch ?? false))
                }
            }
        }
        .alert("Agent nicht gestartet", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .interactiveDismissDisabled(starting)
        .task(id: host?.id) { await loadFolders() }
        .task(id: otherPath) { await checkTyped() }
    }

    @ViewBuilder private func content(_ host: AgentHost) -> some View {
        Section {
            if loadingFolders && folders.isEmpty {
                HStack { ProgressView(); Text("Lade Ordner…").foregroundStyle(.secondary) }
            }
            let shown = showAllFolders ? folders : Array(folders.prefix(Self.recentCount))
            ForEach(shown, id: \.self) { f in
                Button {
                    folder = f
                    otherPath = ""
                    if !nameEdited { name = Self.lastPart(f) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.lastPart(f)).foregroundStyle(.primary)
                            Text(Self.short(f)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if folder == f { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
            }
            if !showAllFolders && folders.count > Self.recentCount {
                Button("Weitere Ordner (\(folders.count - Self.recentCount))") { showAllFolders = true }
            }
        } header: {
            Text("Ordner")
        } footer: {
            if !host.methodLabel.isEmpty {
                Text("Öffnet auf \(host.name) · \(host.methodLabel)"
                     + (host.methodDescription.isEmpty ? "" : "\n\(host.methodDescription)"))
            }
        }

        Section("Anderer Ordner") {
            TextField("~/src/projekt", text: $otherPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.body.monospaced())
                .onChange(of: otherPath) { _, typed in
                    if !typed.isEmpty { folder = nil }
                }
            switch check {
            case .idle: EmptyView()
            case .checking: Label("Prüfe…", systemImage: "hourglass").foregroundStyle(.secondary)
            case .ok: Label("Ordner gefunden", systemImage: "checkmark.circle").foregroundStyle(.green)
            case .failed(let why): Label(why, systemImage: "xmark.circle").foregroundStyle(.red)
            }
        }

        Section {
            // Nur eigene Eingaben zählen; der Vorschlag aus dem Ordner nicht.
            TextField("Name", text: Binding(get: { name }, set: { name = $0; nameEdited = true }))
        } header: {
            Text("Name")
        } footer: {
            Text("Wird der Name der Session und des Fensters.")
        }
    }

    private func loadFolders() async {
        guard let host, host.canLaunch else { return }
        loadingFolders = true
        folders = host.liveFolders
        folders = await client.folders(on: host)
        loadingFolders = false
        if folder == nil, otherPath.isEmpty, let first = folders.first {
            folder = first
            if !nameEdited { name = Self.lastPart(first) }
        }
    }

    /// Prüft einen eingetippten Ordner, 300 ms nach dem letzten Tastendruck.
    private func checkTyped() async {
        let typed = otherPath.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, let host else {
            check = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        check = .checking
        do {
            try await client.checkFolder(typed, on: host)
            guard !Task.isCancelled else { return }
            check = .ok
            if !nameEdited { name = Self.lastPart(typed) }
        } catch {
            guard !Task.isCancelled else { return }
            check = .failed(error.localizedDescription)
        }
    }

    private func start() {
        guard let host, let path = chosenFolder else { return }
        starting = true
        Task {
            defer { starting = false }
            do {
                let id = try await client.launch(in: path, name: name.trimmingCharacters(in: .whitespaces), on: host)
                dismiss()
                onStarted(id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    static func lastPart(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (trimmed as NSString).lastPathComponent
    }

    static func short(_ path: String) -> String {
        let parts = path.split(separator: "/")
        if parts.count >= 2, parts[0] == "Users" || parts[0] == "home" {
            return "~/" + parts.dropFirst(2).joined(separator: "/")
        }
        return path
    }
}
