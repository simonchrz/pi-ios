import PiKit
import SwiftUI
import UIKit

/// Welches Eingabefeld im Chat die Tastatur hat.
enum ChatFocus: Hashable {
    case composer
    case question(String)
}

/// Der Chat einer Session mit Eingabe, Fragen und Aktionen.
struct ChatView: View {
    let sessionID: String
    @Environment(PiClient.self) private var client
    @Environment(DraftStore.self) private var drafts
    @Environment(ReadMarks.self) private var marks
    @Environment(\.scenePhase) private var scenePhase
    @State private var error: String?
    @State private var showModels = false
    @State private var sheet: ChatSheet?
    @State private var confirmQuit = false
    @State private var toast: Toast?
    /// Text, den der Chat wieder anbietet (Abzweigen); der Composer übernimmt ihn.
    @State private var prefill: String?
    @State private var renaming = false
    @State private var newName = ""
    @State private var position = ScrollPosition(edge: .bottom)
    /// Wann der Chat ans Ende scrollt (Regeln in PiKit, mit Tests).
    @State private var follow = ChatFollow()
    /// Höhe des Fragebereichs; gedeckelt, damit Composer und Verlauf
    /// auch bei langen Fragebögen nicht vom Bildschirm rutschen.
    @State private var questionsHeight: CGFloat = 0
    /// Höchste Höhe des Fragebereichs, danach scrollt er selbst.
    static let questionMaxHeight: CGFloat = 340
    /// Suchsheet und Sprungziel für den Highlight-Rahmen.
    @State private var showSearch = false
    @State private var jumpTarget: JumpTarget?
    /// Hinweis „Kontext fast voll“ und wann „Später“ gedrückt wurde.
    @State private var contextHint = ContextHint()
    @FocusState private var focus: ChatFocus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Icon und Kreis des „Zum Ende“-Knopfs: wachsen mit der Systemschrift,
    /// bleiben aber gedeckelt, damit der Knopf nicht übermäßig wird.
    @ScaledMetric(relativeTo: .body) private var jumpIcon: CGFloat = 16
    private var jumpIconSize: CGFloat { min(max(jumpIcon, 12), 28) }

    private var session: SessionState? { client.sessions[sessionID] }

    /// Der Entwurf gehört dem DraftStore, nicht dem Chat: So bleibt er beim
    /// Verlassen der Session erhalten.
    private var draftBinding: Binding<ComposerDraft> {
        let drafts = drafts
        let id = sessionID
        return Binding(get: { drafts[id] }, set: { drafts[id] = $0 })
    }

    var body: some View {
        if let session {
            content(session)
                // Was man offen vor sich hat, ist gelesen, auch was
                // währenddessen fertig wird; im Hintergrund nicht.
                .onChange(of: session.info.notice?.number, initial: true) { markRead() }
                .onChange(of: scenePhase) { markRead() }
        } else {
            ContentUnavailableView("Session beendet", systemImage: "xmark.circle")
        }
    }

    private func content(_ session: SessionState) -> some View {
        let info = session.info
        // Nur der Verlauf liest `session.chat`: Beim Streaming rechnet er
        // allein neu, Eingabe, Fragen und Toolbar bleiben stehen.
        return ChatTranscript(session: session, follow: $follow, position: $position,
                              jumpTarget: $jumpTarget, focus: $focus) { item, text in
            userMenu(item, text: text, info: session.info)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                let queued = client.queuedPrompts(for: sessionID)
                if queued > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "clock")
                        Text(queued == 1 ? "1 Nachricht wartet auf die Verbindung"
                                         : "\(queued) Nachrichten warten auf die Verbindung")
                        Spacer(minLength: 4)
                        Button("Verwerfen", role: .destructive) { client.discardQueued(for: sessionID) }
                            .font(.footnote)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .transition(.opacity)
                }
                if info.compacting {
                    CompactionStatus(sessionID: sessionID)
                        .transition(.opacity)
                }
                if let use = info.contextUse,
                   contextHint.shows(use: use, compacting: info.compacting, canCompact: info.takes("compact")) {
                    ContextBanner(use: use, working: info.working) {
                        run("Kontext kompaktiert") { try await client.compact(sessionID) }
                    } onDismiss: {
                        withAnimation { contextHint.dismiss(at: use) }
                    }
                }
                ExtensionStatus(session: session)
                if !info.questions.isEmpty {
                    // Der Fragebereich bekommt eine eigene, gedeckelte
                    // Scrollfläche: Sonst wächst er mit langen Fragebögen
                    // und presst Verlauf und Composer vom Bildschirm.
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(info.questions) { q in
                                QuestionCard(question: q, sessionID: sessionID, onError: { error = $0 }, focus: $focus)
                            }
                        }
                        // Messen mit `initial: true`: `onGeometryChange` meldet
                        // nur Änderungen. Steht die Größe schon beim ersten
                        // Layout fest (Frage kam im Hintergrund, Chat neu
                        // geöffnet), käme sonst nie ein Wert.
                        .background {
                            GeometryReader { geo in
                                Color.clear.onChange(of: geo.size.height, initial: true) { _, h in
                                    questionsHeight = h
                                }
                            }
                        }
                    }
                    // Noch ungemessen (0) nie auf Höhe 0 setzen: Sonst bliebe
                    // die Karte unsichtbar, obwohl pi auf sie wartet (11.12.).
                    // Ungemessen gilt nur die Obergrenze.
                    .frame(height: questionsHeight > 0 ? min(questionsHeight, Self.questionMaxHeight) : nil)
                    .frame(maxHeight: questionsHeight > 0 ? nil : Self.questionMaxHeight)
                    // Kein Zurücksetzen der Höhe in onDisappear: Das kam beim
                    // Öffnen des Chats nach der ersten Messung an und ließ
                    // die Höhe auf 0 stehen. Neue Fragen messen sich selbst.
                }
                Composer(sessionID: sessionID, working: info.working, onError: { error = $0 },
                         acceptsImages: session.acceptsImages, focus: $focus, draft: draftBinding, prefill: $prefill,
                         commands: SlashCommands.available(remote: session.commands, takes: info.takes),
                         sessionCommands: session.commands, takes: info.takes,
                         acceptsFiles: info.requests.contains("attachment_chunk"),
                         onCommand: { perform($0, info: info) })
            }
            .background(.bar)
            // Schwebender Knopf nach unten: kommt, wenn Simon nicht am
            // Ende steht, und springt dann ans Ende zurück.
            .overlay(alignment: .topTrailing) {
                Button {
                    follow.jumpToEnd().perform(on: $position, reduceMotion: reduceMotion)
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: jumpIconSize, weight: .semibold))
                        .frame(width: jumpIconSize * 2.5, height: jumpIconSize * 2.5)
                        .background(.regularMaterial, in: .circle)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                }
                .accessibilityLabel("Zum Ende")
                .accessibilityHidden(follow.atBottom)
                .padding(.trailing, 16)
                .offset(y: -52)
                .opacity(follow.atBottom ? 0 : 1)
                .allowsHitTesting(!follow.atBottom)
                .animation(.easeOut(duration: 0.2), value: follow.atBottom)
            }
        }
        .navigationTitle(info.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(info.title).font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        let line = headerLine(info)
                        if !line.isEmpty {
                            Text(line).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let use = info.contextUse { ContextMeter(use: use) }
                    }
                    .font(.caption2)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Im Verlauf suchen")
            }
            ToolbarItem(placement: .topBarTrailing) { actions(info) }
        }
        .animation(.default, value: info.compacting)
        .onChange(of: info.contextUse, initial: true) { _, use in contextHint.update(use: use) }
        .overlay(alignment: .top) {
            if let toast {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { if self.toast?.id == toast.id { self.toast = nil } }
                    }
                    .onTapGesture { withAnimation { self.toast = nil } }
            }
        }
        .sheet(isPresented: $showModels) {
            NavigationStack { ModelPickerView(sessionID: sessionID) }
        }
        .sheet(isPresented: $showSearch) {
            ChatSearchSheet(items: session.chat.items) { itemID in
                showSearch = false
                jumpTarget = JumpTarget(itemID: itemID,
                                        rowID: ChatRow.rowID(for: itemID, in: session.chat.items, working: session.info.working) ?? itemID)
            }
        }
        .sheet(item: $sheet) { which in
            NavigationStack {
                switch which {
                case .resume:
                    ResumeView(sessionID: sessionID) { show("Session fortgesetzt") }
                case .tree:
                    TreeView(sessionID: sessionID) { show("Zweig gewechselt") }
                case .stats:
                    StatsView(sessionID: sessionID)
                }
            }
        }
        .confirmationDialog("pi beenden?", isPresented: $confirmQuit, titleVisibility: .visible) {
            Button("Beenden", role: .destructive) {
                run("pi beendet") { try await client.stop(sessionID) }
            }
        } message: {
            Text("Der pi-Prozess dieser Session endet, wie mit /quit im Terminal.")
        }
        .alert("Umbenennen", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Abbrechen", role: .cancel) {}
            Button("Speichern") { run { try await client.rename(sessionID, to: newName) } }
        }
        .onChange(of: session.queueError) { _, message in
            // Ein vorgemerkter Prompt, den pi nach dem Wiederverbinden ablehnte.
            guard let message else { return }
            error = "Vorgemerkte Nachricht nicht gesendet: \(message)"
            client.clearQueueError(for: sessionID)
        }
        .alert("Fehler", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .onAppear { client.open(sessionID) }
        .onChange(of: client.state) { _, state in
            if state.isReady { client.open(sessionID) }
        }
    }

    private func actions(_ info: SessionInfo) -> some View {
        Menu {
            Button("Modell wählen", systemImage: "cpu") { showModels = true }
                .disabled(!info.takes("list_models"))
            Menu("Thinking: \(info.thinking?.label ?? "–")") {
                ForEach(ThinkingLevel.allCases) { level in
                    Button {
                        run { try await client.setThinking(level, for: sessionID) }
                    } label: {
                        if info.thinking == level { Label(level.label, systemImage: "checkmark") } else { Text(level.label) }
                    }
                }
            }
            .disabled(!info.takes("set_thinking_level"))
            Divider()
            Button("Umbenennen", systemImage: "pencil") {
                newName = info.name
                renaming = true
            }
            .disabled(!info.takes("rename"))
            Button("Kontext kompaktieren", systemImage: "arrow.down.right.and.arrow.up.left") {
                run("Kontext kompaktiert") { try await client.compact(sessionID) }
            }
            .disabled(info.working || !info.takes("compact"))
            Button("Extensions neu laden", systemImage: "arrow.clockwise") {
                run("Neu geladen") { try await client.reload(sessionID) }
            }
            .disabled(info.working || !info.takes("reload"))
            Button("Neue Session", systemImage: "plus.bubble") {
                run { try await client.newSession(sessionID) }
            }
            .disabled(info.working || !info.takes("new_session"))
            Divider()
            Button("Statistik", systemImage: "chart.bar") { sheet = .stats }
                .disabled(!info.takes("stats_request"))
            Button("Session fortsetzen…", systemImage: "clock.arrow.circlepath") { sheet = .resume }
                .disabled(!info.takes("list_past_sessions") || !info.takes("resume"))
            Button("Zweige…", systemImage: "arrow.triangle.branch") { sheet = .tree }
                .disabled(!info.takes("list_tree") || !info.takes("navigate_tree"))
            Divider()
            Button("Pi beenden", systemImage: "power", role: .destructive) {
                confirmQuit = true
            }
            .disabled(!info.takes("stop"))
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private func markRead() {
        guard scenePhase == .active, let session else { return }
        marks.markRead(session.info)
    }

    private func headerLine(_ info: SessionInfo) -> String {
        var parts: [String] = []
        if let model = info.model { parts.append(model.displayName) }
        if let cost = info.cost, cost > 0 { parts.append(String(format: "$%.2f", cost)) }
        return parts.joined(separator: " · ")
    }

    private func run(_ success: String? = nil, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                if let success { show(success) }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func show(_ message: String, icon: String = "checkmark.circle.fill") {
        withAnimation { toast = Toast(message: message, icon: icon) }
    }

    /// Ein Slash-Befehl aus dem Eingabefeld.
    private func perform(_ action: SlashAction, info: SessionInfo) {
        switch action {
        case .compact(let instructions):
            run("Kontext kompaktiert") { try await client.compact(sessionID, instructions: instructions) }
        case .newSession:
            run("Neue Session") { try await client.newSession(sessionID) }
        case .showModels:
            showModels = true
        case .setModel(let query):
            run { try await setModel(matching: query) }
        case .thinking(let level):
            run("Thinking: \(level.label)") { try await client.setThinking(level, for: sessionID) }
        case .showRename:
            newName = info.name
            renaming = true
        case .rename(let name):
            run("Umbenannt in „\(name)“") { try await client.rename(sessionID, to: name) }
        case .reload:
            run("Neu geladen") { try await client.reload(sessionID) }
        case .clone:
            run("Session kopiert") { try await client.clone(sessionID) }
        case .showResume:
            sheet = .resume
        case .showTree:
            sheet = .tree
        case .forkHint:
            show("Zum Abzweigen lange auf eine eigene Nachricht drücken.", icon: "hand.tap")
        case .showStats:
            sheet = .stats
        case .quit:
            confirmQuit = true
        case .prompt:
            // Geht im Eingabefeld als Prompt raus.
            break
        }
    }

    private func setModel(matching query: String) async throws {
        let (models, _) = try await client.models(sessionID)
        switch SlashCommands.matchModel(query, in: models) {
        case .unique(let choice):
            try await client.setModel(choice.model, for: sessionID)
            show("Modell: \(choice.model.displayName)")
        case .none:
            throw PiError(code: .invalid, message: "Kein Modell passt zu „\(query)“. /model zeigt alle.")
        case .ambiguous(let hits):
            let names = hits.prefix(5).map(\.id).joined(separator: "\n")
            let more = hits.count > 5 ? "\n…" : ""
            throw PiError(code: .invalid, message: "Mehrere Modelle passen zu „\(query)“:\n\(names)\(more)")
        }
    }

    @ViewBuilder private func userMenu(_ item: ChatItem, text: String, info: SessionInfo) -> some View {
        if !text.isEmpty {
            Button("Kopieren", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
        }
        if let entry = item.entryID, info.takes("fork") {
            Button("Ab hier abzweigen", systemImage: "arrow.triangle.branch") {
                run("Abgezweigt: die Nachricht steht wieder im Eingabefeld") {
                    try await client.fork(at: entry, in: sessionID)
                    prefill = text
                    focus = .composer
                }
            }
            .disabled(info.working)
        }
    }
}

/// Die Sheets des Chats, die Slash-Befehle und das Menü öffnen.
enum ChatSheet: String, Identifiable {
    case resume, tree, stats
    var id: String { rawValue }
}

/// Eine kurze Rückmeldung oben im Chat.
struct Toast: Equatable {
    let id = UUID()
    let message: String
    let icon: String
}

struct ToastView: View {
    let toast: Toast

    var body: some View {
        Label(toast.message, systemImage: toast.icon)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: .capsule)
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.horizontal)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// Status-Texte anderer pi-Extensions (pis Footer).
struct StatusLine: View {
    let ui: ExtensionUI

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(ui.statuses) { status in
                    Text(status.text).lineLimit(1)
                }
            }
            .padding(.horizontal)
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}
