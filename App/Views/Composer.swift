import PhotosUI
import PiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Eingabe für Prompts. Läuft pi gerade, steuert ein Tipp auf Senden den
/// Turn (wie Enter im pi-Terminal); das Menü des Senden-Knopfs stellt ihn
/// hinter den Turn oder bricht den Turn ab und sendet sofort.
struct Composer: View {
    let sessionID: String
    let working: Bool
    let onError: (String) -> Void
    /// Ob das Modell Bilder annimmt; nil, wenn unbekannt.
    let acceptsImages: Bool?
    /// Gehört dem Chat, damit ein Tipp in den Verlauf die Tastatur schließt.
    var focus: FocusState<ChatFocus?>.Binding
    /// Der Entwurf der Session: bleibt erhalten, wenn man sie verlässt.
    @Binding var draft: ComposerDraft
    /// Text, den der Chat ins Feld legen will (Abzweigen). Der Composer
    /// übernimmt ihn ins Feld, nicht in den Chip, und setzt ihn auf nil.
    @Binding var prefill: String?
    /// Die Slash-Befehle, die die Session gerade annimmt.
    let commands: [SlashCommand]
    /// Die Befehle der Session aus ListCommands; nil, solange unbekannt.
    let sessionCommands: [SlashCommand]?
    /// Welche Requests die Session annimmt.
    let takes: (String) -> Bool
    /// Ob die Session Dateien als Anhänge annimmt (attachment_chunk).
    let acceptsFiles: Bool
    /// Führt einen eingebauten Befehl aus.
    let onCommand: (SlashAction) -> Void
    @Environment(PiClient.self) private var client
    @State private var refusal: Refusal?
    @State private var sending = false
    /// Ob gerade Dateien aus der Zwischenablage laden; vom Mac kopierte
    /// kommen erst dann herüber. Solange nichts senden, sonst fehlen sie.
    @State private var pasting = false
    /// Großer Text aus der Zwischenablage steht als zugeklappter Chip
    /// (`draft.chip`) statt im Eingabefeld, damit dieses nicht aufbläht.
    @State private var pastedExpanded = false
    /// Vorschaubilder der angehängten Bilder, nach Bild-ID.
    @State private var thumbs: [UUID: UIImage] = [:]
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFileImporter = false
    /// Ob das Anhängen-Auswahlmenü offen ist; die Zwischenablage wird
    /// erst dann gelesen, nicht schon beim Zeichnen des Chats.
    @State private var showAttach = false
    /// Was die App gerade selbst ins Feld schreibt: kein Einfügen.
    @State private var programmatic: String?
    /// Größe der Senden-/Stopp-/Anhängen-Knopf-Icons: wächst mit der
    /// Systemschrift, bleibt aber innerhalb der Eingabezeile (auch bei
    /// Accessibility-Größen).
    @ScaledMetric(relativeTo: .title2) private var actionIcon: CGFloat = 30
    private var actionIconSize: CGFloat { min(max(actionIcon, 24), 44) }
    /// Das kleine X auf einem Bild-Chip; ähnlich gedeckelt, damit es
    /// das 64-punkt-Bild nicht ganz verdeckt.
    @ScaledMetric(relativeTo: .subheadline) private var removeIcon: CGFloat = 20
    private var removeIconSize: CGFloat { min(max(removeIcon, 16), 28) }

    /// Ab dieser Länge wird eingefügter Text nicht mehr in das Feld
    /// geschrieben, sondern als zugeklappter Chip gezeigt.
    static let pasteCollapseLength = ComposerLogic.pasteCollapseLength

    static let maxAttachments = ComposerDraft.maxImages

    /// Ein Befehl, der so nicht geht, mit dem Text, der sonst gesendet würde.
    struct Refusal {
        let message: String
        let text: String
        let mode: SendMode
    }

    /// Wie ein Prompt zu pi geht, wenn gerade ein Turn läuft.
    enum SendMode {
        /// Nach dem Turn (und sofort, wenn pi ruht).
        case followUp
        /// Nach der laufenden Antwort samt ihren Tool-Aufrufen.
        case steer
        /// Den Turn abbrechen und sofort senden.
        case interrupt
    }

    private var suggestions: [SlashCommand] {
        guard draft.images.isEmpty, focus.wrappedValue == .composer else { return [] }
        return SlashCommands.suggestions(for: draft.text, in: commands)
    }

    /// Auch ohne Verbindung: der Prompt wird dann vorgemerkt.
    private var canSend: Bool {
        ComposerLogic.canSend(text: draft.text, attachments: draft.images.count, files: draft.files.count,
                              chip: draft.chip, sending: sending || pasting, ready: client.isPaired)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let shown = suggestions
            if !shown.isEmpty {
                CommandSuggestions(commands: shown) { command in
                    setText("/\(command.name) ")
                }
            }
            if !draft.images.isEmpty { thumbnails }
            if !draft.files.isEmpty { fileRows }
            if pasting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Liest die Zwischenablage…").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
            }
            if let chip = draft.chip, !chip.isEmpty { pastedChip(chip) }
            inputRow
        }
        // Vorschaubilder fehlen, wenn der Entwurf von früher stammt oder nach
        // einem Sendefehler zurückkommt; nicht mehr gebrauchte fallen weg.
        .task(id: draft.images.map(\.id)) { await updateThumbnails() }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.2), value: suggestions.map(\.id))
        .alert("Befehl nicht gesendet", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
               presenting: refusal) { r in
            // Mit allem, was noch angehängt ist: nichts geht verloren.
            Button("Als Text senden") {
                sendText(r.text, mode: r.mode)
            }
            Button("OK", role: .cancel) {}
        } message: { r in
            Text(r.message)
        }
        .photosPicker(isPresented: $showPhotos, selection: $pickerItems,
                      maxSelectionCount: max(1, draft.roomForImages),
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickerItems) { _, items in load(items) }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in add(camera: image) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                loadFile(url)
            }
        }
        .confirmationDialog("Anhängen", isPresented: $showAttach, titleVisibility: .visible) {
            attachOptions
        } message: {
            if imagesUnsupported {
                Text("Das aktuelle Modell kann keine Bilder lesen.")
            }
        }
    }

    @ViewBuilder
    private var attachOptions: some View {
        if !imagesUnsupported {
            Button("Fotos") { showPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Kamera") { showCamera = true }
            }
        }
        // Die Zwischenablage wird erst beim Antippen gelesen, nicht
        // beim Zeichnen des Dialogs — sonst poppt ständig der
        // iOS-Hinweis "pi eingesetzt aus …".
        Button("Aus Zwischenablage einfügen") { pasteFromClipboard() }
        if acceptsFiles {
            Button("Datei") { showFileImporter = true }
        } else {
            Button("Datei") {}.disabled(true)
        }
    }

    private var thumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(draft.images) { a in
                    thumbnail(a.id)
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 10))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                draft.images.removeAll { $0.id == a.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .font(.system(size: removeIconSize))
                            }
                            .padding(3)
                            .accessibilityLabel("Bild entfernen")
                        }
                }
            }
            .padding(.top, 4)
        }
    }

    private var fileRows: some View {
        VStack(spacing: 6) {
            ForEach(draft.files) { f in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name).font(.footnote).lineLimit(1)
                        Text(byteCount(f.data.count)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        draft.files.removeAll { $0.id == f.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.secondary, .quaternary)
                    }
                    .accessibilityLabel("Datei entfernen")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
        }
    }

    private func byteCount(_ bytes: Int) -> String {
        ByteFormat.string(bytes)
    }

    /// Schreibt großen Text aus dem Feld in den Chip (davorliegender
    /// Feldinhalt bleibt erhalten).
    private func collapsePasted(_ new: String) {
        draft.collapseIntoChip(new)
        pastedExpanded = false
    }

    @ViewBuilder
    private func thumbnail(_ id: UUID) -> some View {
        if let image = thumbs[id] {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle().fill(.quaternary)
        }
    }

    private func updateThumbnails() async {
        let ids = Set(draft.images.map(\.id))
        thumbs = thumbs.filter { ids.contains($0.key) }
        for image in draft.images where thumbs[image.id] == nil {
            if let thumb = await Self.thumbnail(image.data) { thumbs[image.id] = thumb }
        }
    }

    /// Der zugeklappte Chip für eingefügten Text; Antippen klappt aus.
    @ViewBuilder
    private func pastedChip(_ chip: String) -> some View {
        VStack(spacing: 4) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { pastedExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Eingefügter Text").font(.footnote)
                        Text("\(chip.count) Zeichen · " + byteCount(chip.utf8.count))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: pastedExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            if pastedExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ScrollView {
                        Text(chip)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 180)
                    Button("Entfernen", role: .destructive) {
                        draft.chip = nil
                        pastedExpanded = false
                    }
                    .font(.caption)
                }
                .padding(10)
                .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
                .transition(.opacity)
            }
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            attachMenu

            TextField(working ? "Zwischenruf an pi…" : "Nachricht an pi…", text: $draft.text, axis: .vertical)
                .lineLimit(1...8)
                .focused(focus, equals: .composer)
                // Großer Text, der in einem Rutsch reingeklebt wird
                // (System-Einfügen), wandert in den zugeklappten Chip.
                .onChange(of: draft.text) { old, new in
                    let collapse = ComposerLogic.collapsesIntoChip(old: old, new: new, programmatic: programmatic)
                    programmatic = nil
                    if collapse { collapsePasted(new) }
                }
                .onChange(of: prefill, initial: true) { _, value in
                    guard let value else { return }
                    setText(value)
                    prefill = nil
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.background, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))

            if working {
                Button {
                    Task {
                        do { try await client.abort(sessionID) } catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: actionIconSize))
                }
                .tint(.red)
                .accessibilityLabel("Stoppen")
            }

            Button { send(working ? .steer : .followUp) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: actionIconSize))
            }
            .disabled(!canSend)
            .accessibilityLabel("Senden")
            .contextMenu {
                if working {
                    Button("Stoppen und sofort senden", systemImage: "bolt") { send(.interrupt) }
                    Button("Nach dem Turn senden", systemImage: "clock") { send(.followUp) }
                }
            }
        }
    }

    private var imagesUnsupported: Bool { acceptsImages == false }

    /// Fügt ein, was in der Zwischenablage liegt: Dateien (auch Mitschnitte
    /// von Charles) als Dateianhang, ein Bild als Anhang, Text in das Feld.
    private func pasteFromClipboard() {
        let board = UIPasteboard.general
        let kinds = board.itemProviders.map { provider in
            (provider, ClipboardKind.of(types: provider.registeredTypeIdentifiers,
                                        suggestedName: provider.suggestedName,
                                        acceptsImages: !imagesUnsupported))
        }
        let files = kinds.filter { $0.1 == .file }.map { ItemFile($0.0) }
        if !files.isEmpty {
            guard acceptsFiles else {
                onError("Diese Session nimmt keine Dateien an.")
                return
            }
            paste(files)
            return
        }
        if !imagesUnsupported, let image = clipboardImage {
            add(camera: image)
            return
        }
        if let string = board.string {
            let before = draft.text
            guard draft.paste(string) else {
                onError("Die Zwischenablage enthält nichts, das man einfügen könnte.")
                return
            }
            // Selbst geschrieben: kein Einfügen, das in den Chip wandert.
            if draft.text != before { programmatic = draft.text }
            pastedExpanded = false
            return
        }
        onError("Die Zwischenablage enthält nichts, das man einfügen könnte.")
    }

    private func paste(_ files: [ItemFile]) {
        pasting = true
        Task {
            defer { pasting = false }
            for item in files {
                do {
                    let file = try await item.load(maxBytes: ComposerLogic.maxFileBytes)
                    guard draft.addFile(.init(name: file.name, mimeType: file.mimeType, data: file.data)) else {
                        throw ItemFile.Failure.tooLarge(name: file.name)
                    }
                } catch ItemFile.Failure.tooLarge(let name) {
                    onError(ComposerLogic.tooLargeMessage(name: name))
                } catch ItemFile.Failure.unreadable(let types) {
                    onError("Die Datei in der Zwischenablage ließ sich nicht lesen (\(types.joined(separator: ", "))).")
                } catch {
                    onError(error.localizedDescription)
                }
            }
        }
    }

    /// Ein Bild aus der Zwischenablage, falls dort eines liegt.
    private var clipboardImage: UIImage? {
        guard !imagesUnsupported else { return nil }
        let board = UIPasteboard.general
        if let image = board.image { return image }
        guard let images = board.images, let first = images.first else { return nil }
        return first
    }

    private var attachMenu: some View {
        Button {
            showAttach = true
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: actionIconSize))
                .foregroundStyle(imagesUnsupported ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        }
        .disabled(draft.roomForImages == 0 || sending || pasting)
        .accessibilityLabel("Anhänge")
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        Task {
            for item in items {
                guard draft.roomForImages > 0 else { break }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          let thumb = await Self.thumbnail(data)
                    else { throw ImagePreparationError.unreadable }
                    let image = ComposerDraft.Image(data: data)
                    if draft.addImage(image) { thumbs[image.id] = thumb }
                } catch {
                    onError(ImagePreparationError.unreadable.localizedDescription)
                }
            }
        }
    }

    private func add(camera image: UIImage) {
        guard draft.roomForImages > 0, let data = image.jpegData(compressionQuality: 0.95) else { return }
        let attached = ComposerDraft.Image(data: data)
        if draft.addImage(attached) {
            thumbs[attached.id] = image.preparingThumbnail(of: CGSize(width: 192, height: 192)) ?? image
        }
    }

    private func loadFile(_ url: URL) {
        // Dateien aus dem Picker brauchen dessen Sicherheitsfreigabe.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Erst die Größe, dann lesen: eine riesige Datei gar nicht erst laden.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, !draft.fileFits(size: size) {
            onError(ComposerLogic.tooLargeMessage(name: url.lastPathComponent))
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let mime = FileMime.type(forExtension: url.pathExtension)
            guard draft.addFile(.init(name: url.lastPathComponent, mimeType: mime, data: data)) else {
                onError(ComposerLogic.tooLargeMessage(name: url.lastPathComponent))
                return
            }
        } catch {
            onError("Die Datei ließ sich nicht lesen.")
        }
    }

    /// Schreibt Text ins Feld, ohne dass er als Einfügen in den Chip wandert.
    private func setText(_ value: String) {
        guard value != draft.text else { return }
        programmatic = value
        draft.text = value
    }

    private static func thumbnail(_ data: Data) async -> UIImage? {
        await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192))
    }

    private func send(_ mode: SendMode) {
        let decision = ComposerLogic.decide(input: draft.text, hasAttachments: draft.hasAttachments,
                                            chip: draft.chip, remote: sessionCommands, takes: takes)
        switch decision {
        case .nothing:
            return
        case .prompt(let prompt):
            sendText(prompt, mode: mode)
        case .command(let action):
            draft.text = ""
            focus.wrappedValue = nil
            onCommand(action)
        case .refuse(let message, let prompt):
            refusal = Refusal(message: message, text: prompt, mode: mode)
        }
    }

    /// Sendet `typed` mit Chip, Bildern und Dateien des Entwurfs. Schlägt das
    /// fehl, kommt alles zurück, ohne inzwischen Eingegebenes zu überschreiben.
    private func sendText(_ typed: String, mode: SendMode) {
        let sent = draft.take()
        pastedExpanded = false
        // Ein riesiger Chip geht als Textdatei mit; mit Bildern bleibt ihnen
        // die Hälfte des Frames.
        let textRoom = client.imageByteLimit / (sent.images.isEmpty ? 1 : 2)
        let plan = ComposerLogic.outgoing(prompt: typed, chip: sent.chip, limit: textRoom, acceptsFiles: acceptsFiles)
        let outgoing = plan.text
        sending = true
        Task {
            defer { sending = false }
            do {
                let limit = try client.imageRoom(for: outgoing)
                let originals = sent.images.map(\.data)
                // Verkleinern kostet Zeit: nicht auf dem Main Thread.
                let images = try await Task.detached(priority: .userInitiated) {
                    try ImagePreparer.prepare(originals, limit: limit)
                }.value
                let prepared = (plan.chipFile.map { [$0] } ?? []) + sent.files.map(\.prepared)
                switch mode {
                case .followUp, .steer:
                    try await client.prompt(outgoing, images: images, files: prepared, to: sessionID,
                                            delivery: mode == .steer ? .steer : .followUp)
                case .interrupt:
                    try await client.promptInterrupting(outgoing, images: images, files: prepared, to: sessionID)
                }
            } catch {
                // Selbst geschrieben: kein Einfügen, das in den Chip wandert.
                if let restored = draft.restore(sent, typed: typed) { programmatic = restored }
                onError(error.localizedDescription)
            }
        }
    }
}

/// Die Befehle, die zum Getippten passen, über dem Eingabefeld.
struct CommandSuggestions: View {
    let commands: [SlashCommand]
    let onPick: (SlashCommand) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(commands) { c in
                    Button { onPick(c) } label: { row(c) }
                        .buttonStyle(.plain)
                    if c.id != commands.last?.id { Divider().padding(.leading, 12) }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 232)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func row(_ c: SlashCommand) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("/" + c.name).font(.body.monospaced()).foregroundStyle(.primary)
                    if !c.argumentHint.isEmpty {
                        Text(c.argumentHint).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                if !c.description.isEmpty {
                    Text(c.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Text(c.origin.label)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Übernimmt den Befehl ins Eingabefeld")
    }
}

/// Die Kamera, für ein Foto zum Anhängen.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
