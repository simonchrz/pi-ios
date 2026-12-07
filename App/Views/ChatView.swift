import PiKit
import SwiftUI

/// Welches Eingabefeld im Chat die Tastatur hat.
enum ChatFocus: Hashable {
    case composer
    case question(String)
}

/// Der Chat einer Session mit Eingabe, Fragen und Aktionen.
struct ChatView: View {
    let sessionID: String
    @Environment(PiClient.self) private var client
    @State private var error: String?
    @State private var showModels = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var position = ScrollPosition(edge: .bottom)
    /// Der Chat folgt dem Ende, solange Simon nicht nach oben gescrollt hat.
    @State private var following = true
    @State private var atBottom = true
    @State private var scrolling = false
    @FocusState private var focus: ChatFocus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var session: SessionState? { client.sessions[sessionID] }

    var body: some View {
        if let session {
            content(session)
        } else {
            ContentUnavailableView("Session beendet", systemImage: "xmark.circle")
        }
    }

    private func content(_ session: SessionState) -> some View {
        let info = session.info
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if session.chat.truncated {
                    Text("Ältere Nachrichten ausgeblendet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(session.chat.items) { item in
                    ChatItemView(item: item).equatable()
                }
                if info.working, !(session.chat.items.last.map(isStreaming) ?? false) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(info.compacting ? "Kompaktiert…" : "Arbeitet…").foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.visibleRect.maxY >= geo.contentSize.height + geo.contentInsets.bottom - 48
        } action: { _, bottom in
            atBottom = bottom
            // Nur was Simon selbst scrollt, entscheidet übers Folgen;
            // wachsender Inhalt allein schiebt das Ende kurz aus dem Bild.
            if scrolling { following = bottom }
        }
        .onScrollPhaseChange { _, phase in
            scrolling = phase != .idle && phase != .animating
            if phase == .idle { following = atBottom }
        }
        .onScrollGeometryChange(for: CGSize.self) { geo in
            CGSize(width: geo.containerSize.height, height: geo.contentSize.height)
        } action: { old, new in
            // Inhalt wächst (Streaming) oder die Tastatur kommt: unten bleiben.
            if following, !scrolling, new != old {
                // Text kommt in Stücken: sanft nachziehen statt springen.
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
            }
        }
        .onChange(of: session.chat.items.last?.id) { _, _ in
            // Eigener Prompt: wieder ans Ende, auch wenn vorher nach oben gescrollt.
            if session.chat.items.last?.isUser == true {
                following = true
                withAnimation { position.scrollTo(edge: .bottom) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        // Ein Tipp in den Verlauf schließt die Tastatur. Gleichzeitig, damit
        // Knöpfe, aufklappbare Tool-Zeilen und Links weiter reagieren.
        .simultaneousGesture(TapGesture().onEnded { focus = nil })
        .overlay {
            if session.chat.loading && session.chat.items.isEmpty {
                ProgressView("Lade Verlauf…")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let ui = session.chat.extensionUI, !ui.statuses.isEmpty {
                    StatusLine(ui: ui)
                }
                ForEach(info.questions) { q in
                    QuestionCard(question: q, sessionID: sessionID, onError: { error = $0 }, focus: $focus)
                }
                Composer(sessionID: sessionID, working: info.working, onError: { error = $0 },
                         acceptsImages: session.acceptsImages, focus: $focus)
            }
            .background(.bar)
        }
        .navigationTitle(info.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(info.title).font(.headline).lineLimit(1)
                    Text(headerLine(info)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) { actions(info) }
        }
        .sheet(isPresented: $showModels) {
            NavigationStack { ModelPickerView(sessionID: sessionID) }
        }
        .alert("Umbenennen", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Abbrechen", role: .cancel) {}
            Button("Speichern") { run { try await client.rename(sessionID, to: newName) } }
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
                run { try await client.compact(sessionID) }
            }
            .disabled(info.working || !info.takes("compact"))
            Button("Neue Session", systemImage: "plus.bubble") {
                run { try await client.newSession(sessionID) }
            }
            .disabled(info.working || !info.takes("new_session"))
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private func headerLine(_ info: SessionInfo) -> String {
        var parts: [String] = []
        if let model = info.model { parts.append(model.displayName) }
        if let use = info.contextUse { parts.append("\(Int((use * 100).rounded())) % Kontext") }
        if let cost = info.cost, cost > 0 { parts.append(String(format: "$%.2f", cost)) }
        return parts.joined(separator: " · ")
    }

    private func isStreaming(_ item: ChatItem) -> Bool {
        switch item.content {
        case .assistant(_, let streaming, _, _, _, _): streaming
        case .tool(_, _, _, let outcome): outcome == nil
        default: false
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { self.error = error.localizedDescription }
        }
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
