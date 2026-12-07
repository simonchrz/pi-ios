import PiKit
import SwiftUI

/// Die laufenden pi-Sessions und, daneben oder darüber, die geöffnete.
struct SessionsView: View {
    @Environment(PiClient.self) private var client
    @State private var selection: String?
    @State private var showSettings = false
    @State private var showNewAgent = false
    /// Session, deren Löschen (Beenden) gerade bestätigt wird.
    @State private var pendingDelete: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if !client.state.isReady {
                    ConnectionBanner()
                }
                ForEach(client.sortedSessions) { s in
                    SessionListRow(session: s, pendingDelete: $pendingDelete)
                        .tag(s.id)
                }
            }
            .overlay {
                if client.state.isReady && client.sessions.isEmpty {
                    if let host = client.agentHosts.first(where: \.canLaunch) {
                        ContentUnavailableView {
                            Label("Keine Agents", systemImage: "terminal")
                        } description: {
                            Text("Auf \(host.name) läuft gerade kein pi.")
                        } actions: {
                            Button("Agent starten", systemImage: "plus") { showNewAgent = true }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        ContentUnavailableView(
                            "Keine pi-Session",
                            systemImage: "terminal",
                            description: Text("Starte pi auf dem Mac mit der PiRC-Extension.")
                        )
                    }
                }
            }
            .navigationTitle("pi")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Einstellungen", systemImage: "gearshape") { showSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Neuer Agent", systemImage: "plus") { showNewAgent = true }
                        .disabled(!client.state.isReady || client.agentHosts.isEmpty)
                }
            }
            .refreshable { client.reconnectNow() }
            // Verschwindet eine Zeile (Session beendet), während noch eine
            // Swipe-Animation läuft, crasht UICollectionView. Ohne
            // Listen-Animation gibt es dieses Batch-Update nicht.
            .transaction { $0.animation = nil }
        } detail: {
            if let selection, client.sessions[selection] != nil {
                ChatView(sessionID: selection)
                    .id(selection)
            } else {
                ContentUnavailableView("Session wählen", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
        .sheet(isPresented: $showNewAgent) {
            NavigationStack {
                NewAgentView { id in selection = id }
            }
        }
        .onChange(of: client.sessions.keys.sorted()) { _, ids in
            // Ist die geöffnete Session weg, zurück zur Liste.
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }
}

struct ConnectionBanner: View {
    @Environment(PiClient.self) private var client

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            switch client.state {
            case .connecting, .idle:
                ProgressView()
                Text("Verbinde mit dem Relay…")
            case .offline(let reason):
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Offline").bold()
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                    Button("Jetzt erneut versuchen") { client.reconnectNow() }
                        .font(.footnote)
                }
            case .refused(let reason):
                Image(systemName: "xmark.octagon").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Vom Relay abgelehnt").bold()
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                    Button("Neu koppeln") { Task { await client.unpair() } }
                        .font(.footnote)
                }
            case .ready:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }
}

/// Eine Zeile in der Session-Liste: Swipe nach links → „Beenden“,
/// Bestätigung direkt an der Zeile als Alert.
struct SessionListRow: View {
    @Environment(PiClient.self) private var client
    let session: SessionState
    @Binding var pendingDelete: String?

    var body: some View {
        SessionRow(session: session)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    pendingDelete = session.id
                } label: {
                    Label("Beenden", systemImage: "trash")
                }
                .tint(.red)
            }
            .alert("Session beenden?", isPresented: Binding(
                get: { pendingDelete == session.id },
                set: { if !$0 && pendingDelete == session.id { pendingDelete = nil } }
            )) {
                Button("Beenden", role: .destructive) {
                    Task {
                        try? await client.stop(session.id)
                        pendingDelete = nil
                    }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("pi wird heruntergefahren und die Session verschwindet aus der Liste.")
            }
    }
}

struct SessionRow: View {
    let session: SessionState

    var body: some View {
        let info = session.info
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if info.working || info.compacting {
                    ProgressView().controlSize(.mini)
                } else if !info.questions.isEmpty {
                    Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
                }
                Text(info.title).font(.headline).lineLimit(1)
            }
            Text(subtitle(info))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let notice = info.notice, !notice.text.isEmpty {
                Text(notice.text)
                    .font(.subheadline)
                    .foregroundStyle(notice.kind == .failed ? .red : .primary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private func subtitle(_ info: SessionInfo) -> String {
        var parts = [info.hostLabel.isEmpty ? info.hostname : info.hostLabel, info.shortCwd]
        if let model = info.model { parts.append(model.displayName) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
