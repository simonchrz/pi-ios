import PhotosUI
import PiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Eingabe für Prompts. Läuft pi gerade, wird der Prompt nach dem Turn
/// ausgeführt; über das Menü des Senden-Knopfs unterbricht er stattdessen.
struct Composer: View {
    let sessionID: String
    let working: Bool
    let onError: (String) -> Void
    /// Ob das Modell Bilder annimmt; nil, wenn unbekannt.
    let acceptsImages: Bool?
    /// Gehört dem Chat, damit ein Tipp in den Verlauf die Tastatur schließt.
    var focus: FocusState<ChatFocus?>.Binding
    @Binding var text: String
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
    @State private var attachments: [Attachment] = []
    @State private var files: [FileAttachment] = []
    /// Großer Text aus der Zwischenablage: als zugeklappter Chip statt
    /// im Eingabefeld, damit dieses nicht aufpläht.
    @State private var pasted: PastedText?
    @State private var pastedExpanded = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFileImporter = false
    /// Ob das Anhängen-Auswahlmenü offen ist; die Zwischenablage wird
    /// erst dann gelesen, nicht schon beim Zeichnen des Chats.
    @State private var showAttach = false
    /// Was die App gerade selbst ins Feld schreibt: kein Einfügen.
    @State private var programmatic: String?

    /// Ein angehängtes Bild: das Original, verkleinert wird beim Senden.
    struct Attachment: Identifiable {
        let id = UUID()
        let data: Data
        let thumbnail: UIImage
    }

    /// Eine angehängte Datei; ihre Bytes gehen als AttachmentChunks.
    struct FileAttachment: Identifiable {
        let id = UUID()
        let name: String
        let mimeType: String
        let data: Data
    }

    /// Ein großer Textbaustein aus der Zwischenablage.
    struct PastedText: Identifiable {
        let id = UUID()
        let text: String
    }

    /// Ab dieser Länge wird eingefügter Text nicht mehr in das Feld
    /// geschrieben, sondern als zugeklappter Chip gezeigt.
    static let pasteCollapseLength = ComposerLogic.pasteCollapseLength

    static let maxAttachments = 10

    /// Ein Befehl, der so nicht geht, mit dem Text, der sonst gesendet würde.
    struct Refusal {
        let message: String
        let text: String
        let delivery: PiClient.Delivery
    }

    private var suggestions: [SlashCommand] {
        guard attachments.isEmpty, focus.wrappedValue == .composer else { return [] }
        return SlashCommands.suggestions(for: text, in: commands)
    }

    private var canSend: Bool {
        ComposerLogic.canSend(text: text, attachments: attachments.count, files: files.count,
                              chip: pasted?.text, sending: sending, ready: client.state.isReady)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let shown = suggestions
            if !shown.isEmpty {
                CommandSuggestions(commands: shown) { command in
                    setText("/\(command.name) ")
                }
            }
            if !attachments.isEmpty { thumbnails }
            if !files.isEmpty { fileRows }
            if let pasted { pastedChip(pasted) }
            inputRow
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.2), value: suggestions.map(\.id))
        .alert("Befehl nicht gesendet", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
               presenting: refusal) { r in
            // Mit allem, was noch angehängt ist: nichts geht verloren.
            Button("Als Text senden") {
                sendText(r.text, chip: pasted?.text, images: attachments, files: files, delivery: r.delivery)
            }
            Button("OK", role: .cancel) {}
        } message: { r in
            Text(r.message)
        }
        .photosPicker(isPresented: $showPhotos, selection: $pickerItems,
                      maxSelectionCount: Self.maxAttachments - attachments.count,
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
                ForEach(attachments) { a in
                    Image(uiImage: a.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 10))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                attachments.removeAll { $0.id == a.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .font(.system(size: 20))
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
            ForEach(files) { f in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name).font(.footnote).lineLimit(1)
                        Text(byteCount(f.data.count)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        files.removeAll { $0.id == f.id }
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
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Schreibt großen Text aus dem Feld in den Chip (davorliegender
    /// Feldinhalt bleibt erhalten).
    private func collapsePasted(_ new: String) {
        let merged = ComposerLogic.mergeChips(pasted?.text, new)
        pasted = PastedText(text: merged)
        pastedExpanded = false
        text = ""
    }

    /// Der zugeklappte Chip für eingefügten Text; Antippen klappt aus.
    @ViewBuilder
    private func pastedChip(_ item: PastedText) -> some View {
        VStack(spacing: 4) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { pastedExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Eingefügter Text").font(.footnote)
                        Text("\(item.text.count) Zeichen · " + byteCount(item.text.utf8.count))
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
                        Text(item.text)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 180)
                    Button("Entfernen", role: .destructive) {
                        pasted = nil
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

            TextField(working ? "Nachricht für danach…" : "Nachricht an pi…", text: $text, axis: .vertical)
                .lineLimit(1...8)
                .focused(focus, equals: .composer)
                // Großer Text, der in einem Rutsch reingeklebt wird
                // (System-Einfügen), wandert in den zugeklappten Chip.
                .onChange(of: text) { old, new in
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
                    Image(systemName: "stop.circle.fill").font(.system(size: 30))
                }
                .tint(.red)
                .accessibilityLabel("Stoppen")
            }

            Button { send(.followUp) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .disabled(!canSend)
            .accessibilityLabel("Senden")
            .contextMenu {
                if working {
                    Button("Sofort senden (unterbricht)", systemImage: "bolt") { send(.steer) }
                    Button("Nach dem Turn senden", systemImage: "clock") { send(.followUp) }
                }
            }
        }
    }

    private var imagesUnsupported: Bool { acceptsImages == false }

    /// Fügt, was auch immer in der Zwischenablage liegt ein: ein Bild
    /// als Anhang, eine Datei-URL als Dateianhang, Text in das Feld.
    private func pasteFromClipboard() {
        let board = UIPasteboard.general
        if !imagesUnsupported, let image = clipboardImage {
            add(camera: image)
            return
        }
        if acceptsFiles, let url = board.url, url.isFileURL {
            loadFile(url)
            return
        }
        if let string = board.string {
            switch ComposerLogic.classify(clipboard: string) {
            case .chip(let chipText):
                pasted = PastedText(text: ComposerLogic.mergeChips(pasted?.text, chipText))
                pastedExpanded = false
            case .append(let shortText):
                setText(ComposerLogic.appended(into: text, from: shortText))
            case .nothing:
                onError("Die Zwischenablage enthält nichts, das man einfügen könnte.")
            }
            return
        }
        onError("Die Zwischenablage enthält nichts, das man einfügen könnte.")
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
                .font(.system(size: 30))
                .foregroundStyle(imagesUnsupported ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        }
        .disabled(attachments.count >= Self.maxAttachments || sending)
        .accessibilityLabel("Anhänge")
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        Task {
            for item in items {
                guard attachments.count < Self.maxAttachments else { break }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          let thumb = await Self.thumbnail(data)
                    else { throw ImagePreparationError.unreadable }
                    attachments.append(Attachment(data: data, thumbnail: thumb))
                } catch {
                    onError(ImagePreparationError.unreadable.localizedDescription)
                }
            }
        }
    }

    private func add(camera image: UIImage) {
        guard attachments.count < Self.maxAttachments, let data = image.jpegData(compressionQuality: 0.95) else { return }
        attachments.append(Attachment(data: data, thumbnail: image.preparingThumbnail(of: CGSize(width: 192, height: 192)) ?? image))
    }

    private func loadFile(_ url: URL) {
        // Dateien aus dem Picker brauchen dessen Sicherheitsfreigabe; eine
        // URL aus der Zwischenablage hat keine, dann liefert der Aufruf false.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let existing = files.map(\.data.count)
        // Erst die Größe, dann lesen: eine riesige Datei gar nicht erst laden.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           !ComposerLogic.fileFits(size: size, existing: existing) {
            onError(Self.tooLargeMessage(url.lastPathComponent))
            return
        }
        do {
            let data = try Data(contentsOf: url)
            guard ComposerLogic.fileFits(size: data.count, existing: existing) else {
                onError(Self.tooLargeMessage(url.lastPathComponent))
                return
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(FileAttachment(name: url.lastPathComponent, mimeType: mime, data: data))
        } catch {
            onError("Die Datei ließ sich nicht lesen.")
        }
    }

    private static func tooLargeMessage(_ name: String) -> String {
        let limit = ByteCountFormatter.string(fromByteCount: Int64(ComposerLogic.maxFileBytes), countStyle: .file)
        return "„\(name)“ ist zu groß: Dateien dürfen zusammen höchstens \(limit) haben."
    }

    /// Schreibt Text ins Feld, ohne dass er als Einfügen in den Chip wandert.
    private func setText(_ value: String) {
        guard value != text else { return }
        programmatic = value
        text = value
    }

    private static func thumbnail(_ data: Data) async -> UIImage? {
        await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192))
    }

    private func send(_ delivery: PiClient.Delivery) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = attachments
        let sentFiles = files
        guard !prompt.isEmpty || !sent.isEmpty || !sentFiles.isEmpty || !(pasted?.text.isEmpty ?? true) else { return }
        switch SlashCommands.parse(prompt, remote: sessionCommands, takes: takes) {
        case .text:
            sendText(prompt, chip: pasted?.text, images: sent, files: sentFiles, delivery: delivery)
        case .action(.prompt(let command)):
            // Befehl einer Extension, ein Prompt-Template oder ein Skill.
            sendText(command, chip: pasted?.text, images: sent, files: sentFiles, delivery: delivery)
        case .action(let action):
            guard sent.isEmpty, sentFiles.isEmpty else {
                refusal = Refusal(message: "Bilder und Dateien lassen sich nicht mit einem Befehl senden.", text: prompt, delivery: delivery)
                return
            }
            text = ""
            focus.wrappedValue = nil
            onCommand(action)
        case .refused(let why):
            guard sent.isEmpty, sentFiles.isEmpty else {
                sendText(prompt, chip: pasted?.text, images: sent, files: sentFiles, delivery: delivery)
                return
            }
            refusal = Refusal(message: why, text: prompt, delivery: delivery)
        }
    }

    /// Sendet `typed` mit dem Chip davor. Schlägt das fehl, kommen Text,
    /// Chip, Bilder und Dateien zurück, ohne Neues zu überschreiben.
    private func sendText(_ typed: String, chip: String?, images sent: [Attachment],
                          files sentFiles: [FileAttachment], delivery: PiClient.Delivery) {
        let outgoing = ComposerLogic.outgoing(prompt: typed, chip: chip)
        setText("")
        attachments = []
        files = []
        pasted = nil
        pastedExpanded = false
        sending = true
        Task {
            defer { sending = false }
            do {
                let limit = try client.imageRoom(for: outgoing)
                let originals = sent.map(\.data)
                // Verkleinern kostet Zeit: nicht auf dem Main Thread.
                let images = try await Task.detached(priority: .userInitiated) {
                    try ImagePreparer.prepare(originals, limit: limit)
                }.value
                let prepared = sentFiles.map { PreparedFile(name: $0.name, mimeType: $0.mimeType, data: $0.data) }
                try await client.prompt(outgoing, images: images, files: prepared, to: sessionID, delivery: delivery)
            } catch {
                let back = ComposerLogic.restore(typed: typed, chip: chip, field: text, currentChip: pasted?.text)
                if let restored = back.text { setText(restored) }
                if let restoredChip = back.chip, restoredChip != pasted?.text { pasted = PastedText(text: restoredChip) }
                attachments = sent + attachments
                files = sentFiles + files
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
