import PiKit
import SwiftUI
import UserNotifications

/// Die laufenden pi-Sessions und, daneben oder darüber, die geöffnete.
struct SessionsView: View {
    @Environment(PiClient.self) private var client
    @Environment(NotificationRouter.self) private var router
    @Environment(ReadMarks.self) private var marks
    @Environment(DraftStore.self) private var drafts
    @Environment(\.scenePhase) private var scenePhase
    private let quickActions = QuickActionRouter.shared
    /// Was aus der Teilen-Erweiterung nicht mehr in den Entwurf passte.
    @State private var importNote: String?
    @State private var selection: String?
    @State private var showSettings = false
    @State private var showNewAgent = false
    /// Session, deren Löschen (Beenden) gerade bestätigt wird.
    @State private var pendingDelete: String?
    /// Warum das Beenden nicht ging (etwa: pi arbeitet und lässt sich nicht abbrechen).
    @State private var stopError: String?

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
            // Die Zahl am App-Icon: Sessions mit Neuem seit dem letzten Ansehen.
            .onChange(of: marks.unreadCount(client.sessions.values.map(\.info)), initial: true) { _, count in
                UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
            }
            // Verschwindet eine Zeile (Session beendet), darf das nicht
            // mitten in einer Swipe- oder Alert-Animation passieren —
            // sonst crasht UICollectionView. Listen-Animation aus und der
            // Alert hängt an der stabilen Liste, nicht an der Zeile.
            .transaction { $0.animation = nil }
            .alert("Session beenden?", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )) {
                Button("Beenden", role: .destructive) {
                    guard let id = pendingDelete else { return }
                    Task {
                        // Erst kurz warten, damit die Swipe-/Alert-Animation
                        // abgeklapppt ist; verschwindet die Zeile mitten in
                        // einer Animation, crasht UICollectionView.
                        try? await Task.sleep(for: .milliseconds(350))
                        do {
                            try await client.stop(id)
                        } catch {
                            stopError = error.localizedDescription
                        }
                        pendingDelete = nil
                    }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("pi wird heruntergefahren und die Session verschwindet aus der Liste.")
            }
        } detail: {
            if let selection, client.sessions[selection] != nil {
                ChatView(sessionID: selection)
                    .id(selection)
            } else {
                ContentUnavailableView("Session wählen", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
        .alert("Session nicht beendet", isPresented: Binding(
            get: { stopError != nil },
            set: { if !$0 { stopError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(stopError ?? "")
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
            openPending()
            openQuickAction()
        }
        // Kurzbefehle am App-Icon: nur mit Verbindung neu setzen, sonst
        // blieben ohne Relay keine übrig; die alten gelten bis dahin weiter.
        .onChange(of: quickActionList, initial: true) { _, actions in
            guard client.state.isReady else { return }
            quickActions.publish(actions)
        }
        .onChange(of: client.state.isReady) { _, ready in
            if ready { quickActions.publish(quickActionList) }
        }
        .onChange(of: quickActions.pending, initial: true) { _, _ in openQuickAction() }
        .onChange(of: client.agentHosts.contains(where: \.canLaunch)) { _, _ in openQuickAction() }
        // Eine angetippte Mitteilung öffnet ihre Session, sobald sie bekannt ist.
        .onChange(of: router.pendingSession, initial: true) { _, _ in openPending() }
        // Geteiltes aus anderen Apps in die Entwürfe holen und die Session öffnen.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { importShared() }
        }
        // Die Teilen-Erweiterung zeigt die Sessions, die die App zuletzt kannte.
        .onChange(of: sharedSessions, initial: true) { _, sessions in
            guard client.state.isReady else { return }
            try? ShareInbox.shared()?.writeSessions(sessions)
        }
        .alert("Nicht alles übernommen", isPresented: Binding(get: { importNote != nil },
                                                              set: { if !$0 { importNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importNote ?? "")
        }
        // Wird anderswo ein Turn fertig oder fragt pi, kurz spürbar machen;
        // in der offenen Session sieht man es ohnehin.
        .sensoryFeedback(trigger: client.latestNotice) { _, notice in
            guard let notice, notice.sessionID != selection else { return nil }
            let feedback: SensoryFeedback = switch notice.kind {
            case .finished: .success
            case .failed: .error
            case .question: .warning
            }
            return feedback
        }
    }

    private var sharedSessions: [SharedSession] {
        client.sortedSessions.map { s in
            let info = s.info
            let host = info.hostLabel.isEmpty ? info.hostname : info.hostLabel
            return SharedSession(id: info.id, title: info.title,
                                 subtitle: [host, info.shortCwd].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }

    /// Übernimmt, was die Teilen-Erweiterung abgelegt hat, in die Entwürfe
    /// und öffnet die Session des Letzten.
    private func importShared() {
        guard let inbox = ShareInbox.shared() else { return }
        var dropped = 0
        var last: String?
        for item in inbox.drain() where !item.isEmpty {
            var draft = drafts[item.session]
            dropped += draft.merge(item)
            drafts[item.session] = draft
            last = item.session
        }
        if let last { router.pendingSession = last }
        if dropped > 0 {
            importNote = dropped == 1 ? "Ein Bild oder eine Datei passte nicht mehr in den Entwurf."
                                      : "\(dropped) Bilder oder Dateien passten nicht mehr in den Entwurf."
        }
    }

    private var quickActionList: [QuickAction] {
        QuickAction.list(sessions: sharedSessions, canLaunch: client.agentHosts.contains(where: \.canLaunch))
    }

    /// Führt einen angetippten Kurzbefehl aus, sobald das geht: Eine Session
    /// geht den Weg einer Mitteilung (`pendingSession`), der neue Agent
    /// wartet auf einen Rechner, der ihn starten kann.
    private func openQuickAction() {
        switch quickActions.pending {
        case .session(let id):
            quickActions.pending = nil
            router.pendingSession = id
        case .newAgent:
            guard client.agentHosts.contains(where: \.canLaunch) else { return }
            quickActions.pending = nil
            showNewAgent = true
        case nil:
            break
        }
    }

    private func openPending() {
        guard let id = router.pendingSession, client.sessions[id] != nil else { return }
        selection = id
        router.pendingSession = nil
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

/// Eine Zeile in der Session-Liste: Swipe nach links → „Beenden“ oder
/// Druck halten; der Bestätigungs-Alert hängt an der Liste, nicht an der
/// Zeile, damit die Zeile beim Dimissen nie mitten im Alert ist.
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
            .contextMenu {
                Button(role: .destructive) {
                    pendingDelete = session.id
                } label: {
                    Label("Session beenden", systemImage: "trash")
                }
            }
    }
}

struct SessionRow: View {
    @Environment(ReadMarks.self) private var marks
    let session: SessionState

    var body: some View {
        let info = session.info
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                switch SessionListMark(info, unread: marks.isUnread(info)) {
                case .asking:
                    Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
                        .accessibilityLabel("Wartet auf Antwort")
                case .busy:
                    ProgressView().controlSize(.mini)
                case .unread:
                    Circle().fill(.tint).frame(width: 9, height: 9)
                        .accessibilityLabel("Neu")
                case .quiet:
                    EmptyView()
                }
                Text(info.title).font(.headline).lineLimit(1)
            }
            Text(subtitle(info))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let wait = session.waiting {
                // Läuft gerade ein Befehl, der nur wartet (etwa auf die CI).
                Label(wait.label, systemImage: "hourglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let preview = info.preview {
                PreviewLine(preview: preview)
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

/// Die letzte Nachricht (oder offene Frage) unter einer Session, mit ihrer
/// Zeit am Ende. Die Zeit ist eine Momentaufnahme: Die Liste zeichnet bei
/// jeder neuen Ankündigung neu, das reicht für „heute/gestern“.
private struct PreviewLine: View {
    let preview: SessionPreview

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(prefix)\(Text(preview.text).foregroundStyle(color))")
            Spacer(minLength: 0)
            if let at = preview.at {
                Text(ListTime.text(at))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .layoutPriority(1)
            }
        }
        .font(.subheadline)
        .lineLimit(2)
    }

    private var prefix: Text {
        preview.fromUser ? Text("Du: ").foregroundStyle(.secondary) : Text(verbatim: "")
    }

    private var color: Color {
        switch preview.style {
        case .normal: .primary
        case .failed: .red
        case .question: .orange
        }
    }
}
