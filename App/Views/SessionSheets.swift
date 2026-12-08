import PiKit
import SwiftUI

/// /resume: gespeicherte Sessions dieses Ordners oder aller Ordner.
struct ResumeView: View {
    let sessionID: String
    let onResumed: () -> Void
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var allFolders = false
    @State private var sessions: [PastSessionInfo] = []
    @State private var truncated = false
    @State private var loading = true
    @State private var resuming: String?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Toggle("Alle Ordner", isOn: $allFolders)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
            Section {
                ForEach(sessions) { s in
                    Button { resume(s) } label: { row(s) }
                        .disabled(resuming != nil)
                }
            } footer: {
                if truncated { Text("Ältere Sessions sind ausgelassen.") }
            }
        }
        .overlay {
            if loading {
                ProgressView()
            } else if sessions.isEmpty, error == nil {
                ContentUnavailableView("Keine gespeicherten Sessions", systemImage: "clock",
                                       description: Text(allFolders ? "pi hat noch keine Sessions gespeichert." : "Schalte „Alle Ordner“ ein, um andere Ordner zu sehen."))
            }
        }
        .navigationTitle("Session fortsetzen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
        }
        .task(id: allFolders) { await load() }
    }

    private func row(_ s: PastSessionInfo) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title).foregroundStyle(.primary).lineLimit(2)
                Text(details(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if resuming == s.id { ProgressView() }
        }
    }

    private func details(_ s: PastSessionInfo) -> String {
        var parts: [String] = []
        if allFolders, !s.cwd.isEmpty { parts.append(NewAgentView.short(s.cwd)) }
        if let date = s.modifiedAt { parts.append(date.formatted(.relative(presentation: .named))) }
        parts.append(s.messageCount == 1 ? "1 Nachricht" : "\(s.messageCount) Nachrichten")
        return parts.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            (sessions, truncated) = try await client.pastSessions(sessionID, allFolders: allFolders)
            error = nil
        } catch {
            sessions = []
            self.error = error.localizedDescription
        }
    }

    private func resume(_ s: PastSessionInfo) {
        resuming = s.id
        Task {
            defer { resuming = nil }
            do {
                try await client.resume(s.path, in: sessionID)
                dismiss()
                onResumed()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// /tree: die Zweige der Session, zum Wechseln.
struct TreeView: View {
    let sessionID: String
    let onSwitched: () -> Void
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var branches: [BranchInfo] = []
    @State private var truncated = false
    @State private var loading = true
    @State private var chosen: BranchInfo?
    @State private var switching = false
    @State private var error: String?
    @State private var search = ""

    /// Der Zweig, auf dem die Session gerade steht.
    private var current: [BranchInfo] { branches.filter(\.current) }
    /// Die anderen Zweige, newest first, nach der Suche gefiltert.
    private var others: [BranchInfo] {
        let rest = branches.filter { !$0.current }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return rest }
        return rest.filter {
            $0.prompt.localizedCaseInsensitiveContains(needle) || $0.last.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        branchesList
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Zweige durchsuchen")
        .overlay {
            if loading {
                ProgressView()
            } else if switching {
                ProgressView("Wechsle…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
            } else if branches.count <= 1, error == nil {
                ContentUnavailableView("Keine anderen Zweige", systemImage: "arrow.triangle.branch",
                                       description: Text("Zweige entstehen, wenn du abzweigst oder im Baum zurückgehst."))
            }
        }
        .navigationTitle("Zweige")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
        }
        .confirmationDialog("Zu diesem Zweig wechseln?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                            titleVisibility: .visible, presenting: chosen) { b in
            Button("Wechseln") { navigate(b, summarize: false) }
            Button("Wechseln und Verlassenes zusammenfassen") { navigate(b, summarize: true) }
        } message: { _ in
            Text("Der aktuelle Zweig bleibt gespeichert. Zusammenfassen lässt pi ihn als Notiz an der neuen Stelle zusammenfassen.")
        }
        .task { await load() }
    }

    @ViewBuilder private var branchesList: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if !current.isEmpty {
                Section {
                    ForEach(current) { b in row(b).disabled(true) }
                }
            }
            Section("Andere Zweige") {
                if others.isEmpty, !search.isEmpty {
                    Text("Kein Zweig passt zur Suche.").foregroundStyle(.secondary)
                }
                ForEach(others) { b in
                    Button { chosen = b } label: { row(b) }
                        .disabled(b.leafID.isEmpty || switching)
                }
                if truncated {
                    Text("Ältere Zweige sind ausgelassen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ b: BranchInfo) -> some View {
        HStack(alignment: .top) {
            Image(systemName: b.current ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(b.current ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 3) {
                Text(b.prompt.isEmpty ? "Ohne Nachrichten" : b.prompt).foregroundStyle(.primary).lineLimit(2)
                if !b.last.isEmpty {
                    Text(b.last).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(details(b)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func details(_ b: BranchInfo) -> String {
        var parts: [String] = []
        if b.current { parts.append("aktuell") }
        parts.append(b.messageCount == 1 ? "1 Nachricht" : "\(b.messageCount) Nachrichten")
        if let date = b.modifiedAt { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        defer { loading = false }
        do {
            (branches, truncated) = try await client.tree(sessionID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func navigate(_ b: BranchInfo, summarize: Bool) {
        switching = true
        Task {
            defer { switching = false }
            do {
                try await client.navigate(to: b.leafID, summarize: summarize, in: sessionID)
                dismiss()
                onSwitched()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// /stats: Tokens, Kosten und Kontext der Session.
struct StatsView: View {
    let sessionID: String
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var stats: SessionStats?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if let stats {
                Section("Kontext") {
                    if let use = stats.contextUse, let tokens = stats.contextTokens {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: use)
                            Text("\(tokens.formatted()) von \(stats.contextWindow.formatted()) Tokens (\(Int((use * 100).rounded())) %)")
                                .font(.callout).monospacedDigit()
                        }
                    } else {
                        Text("Gerade unbekannt, z.B. direkt nach dem Kompaktieren.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    value("Eingabe", stats.inputTokens)
                    value("Ausgabe", stats.outputTokens)
                    value("Cache gelesen", stats.cacheReadTokens)
                    value("Cache geschrieben", stats.cacheWriteTokens)
                    value("Zusammen", stats.totalTokens).bold()
                } header: {
                    Text("Tokens")
                } footer: {
                    Text("Über die ganze Session-Datei, alle Zweige, wie pi zählt.")
                }
                Section("Kosten") {
                    LabeledContent("Gesamt", value: stats.cost, format: .currency(code: "USD"))
                }
            }
        }
        .overlay { if stats == nil, error == nil { ProgressView() } }
        .navigationTitle("Statistik")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func value(_ label: String, _ n: UInt64) -> some View {
        LabeledContent(label) { Text(n.formatted()).monospacedDigit() }
    }

    private func load() async {
        do {
            stats = try await client.stats(sessionID)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Suche im Verlauf dieser Session: Treffer als Knapper, ein Tipp springt
/// in den Chat. Gesucht wird kurz nach dem Tippen und abseits des
/// Hauptthreads: Lange Tool-Ausgaben sollen das Tippen nicht bremsen.
struct ChatSearchSheet: View {
    let items: [ChatItem]
    let onJump: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [ChatSearch.Hit] = []
    /// Der Begriff, zu dem `hits` gehört.
    @State private var searched = ""

    private var needle: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if needle.isEmpty {
                    Text("Suchbegriff eingeben — gesucht wird in Nachrichten, Befehlen und Ergebnissen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if hits.isEmpty {
                    if searched == needle {
                        Text("Nichts gefunden.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } else {
                    ForEach(hits) { hit in
                        Button {
                            onJump(hit.itemID)
                        } label: {
                            Text(hit.snippet)
                                .font(.footnote)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .navigationTitle("Verlauf durchsuchen")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: "Im Verlauf suchen")
            .task(id: needle) { await search(needle) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
    }

    /// Sucht nach einer kurzen Pause; ein neuer Tastendruck bricht ab.
    /// Bis neue Treffer da sind, bleiben die alten stehen.
    private func search(_ needle: String) async {
        guard !needle.isEmpty else {
            hits = []
            searched = ""
            return
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let items = self.items
        let found = await Task.detached(priority: .userInitiated) {
            ChatSearch.hits(query: needle, in: items)
        }.value
        guard !Task.isCancelled else { return }
        hits = found
        searched = needle
    }
}
