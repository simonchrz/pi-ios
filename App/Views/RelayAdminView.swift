import PiKit
import SwiftUI

/// Freigabe wartender Rechner und Verwaltung der registrierten Geräte.
struct RelayAdminView: View {
    @Environment(PiClient.self) private var client

    @State private var renameTarget: RegisteredDeviceInfo?
    @State private var renameLabel = ""
    @State private var removeTarget: RegisteredDeviceInfo?
    @State private var showIssueToken = false
    @State private var issued: (token: String, expiresAt: Date?)?
    @State private var issueRole: RelayRole = .client
    @State private var issueLabel = ""
    @State private var issueLifetime = 900.0
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section("Warten auf Freigabe") {
            if client.pendingHosts.isEmpty {
                Text("Keine.")
            } else {
                ForEach(client.pendingHosts, id: \.publicKey) { host in
                    PendingHostRow(
                        host: host,
                        approve: { Task { await act { try await client.approveHost(host) } } },
                        reject: { Task { await act { try await client.rejectHost(host) } } }
                    )
                }
            }
        }
        Section {
            ForEach(client.registeredKeys, id: \.publicKey) { key in
                KeyRow(key: key, isSelf: key.publicKey == selfKey)
                    .onTapGesture { renameTarget = key; renameLabel = key.label }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if key.publicKey != selfKey {
                            Button(role: .destructive) {
                                removeTarget = key
                            } label: {
                                Label("Entfernen", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
            }
            Button {
                resetIssue(); showIssueToken = true
            } label: {
                Text("Token ausstellen")
            }
                .disabled(client.state != .ready)
        } header: {
            Text("Geräte")
        } footer: {
            Text("Gerät antippen um es umzubenennen, wischen um es zu entfernen. Das eigene Gerät lässt sich nicht entfernen — dafür gibt es die Abmeldung.")
        }
        .alert("Umbenennen", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Name", text: $renameLabel)
            Button("Übernehmen") {
                if let target = renameTarget, !renameLabel.isEmpty {
                    let label = renameLabel
                    Task { await act { try await client.renameKey(target, to: label) } }
                }
                renameTarget = nil
            }
            Button("Abbrechen", role: .cancel) { renameTarget = nil }
        } message: {
            Text("Höchstens 128 Zeichen.")
        }
        .alert("Gerät entfernen?", isPresented: Binding(
            get: { removeTarget != nil },
            set: { if !$0 { removeTarget = nil } }
        )) {
            Button("Entfernen", role: .destructive) {
                if let target = removeTarget {
                    Task { await act { try await client.removeKey(target) } }
                }
                removeTarget = nil
            }
            Button("Abbrechen", role: .cancel) { removeTarget = nil }
        } message: {
            Text("Die laufenden Verbindungen des Geräts fallen sofort.")
        }
        .alert("Fehler", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("Ok") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .sheet(isPresented: $showIssueToken) {
            issueTokenSheet
        }
    }

    // MARK: - Token ausstellen

    private var issueTokenSheet: some View {
        NavigationStack {
            Form {
                if let issued {
                    Section {
                        Text(issued.token)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        if let until = issued.expiresAt {
                            Text("Gültig bis \(until.formatted(date: .omitted, time: .shortened))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button("In die Zwischenablage kopieren") {
                            UIPasteboard.general.string = issued.token
                        }
                    } header: {
                        Text("Token")
                    } footer: {
                        Text("Im Relay mit `pirc-relay add-client` bzw. beim Koppeln eines neuen Geräts eingeben. Es lässt sich nur einmal verwenden.")
                    }
                    Button("Schließen") { showIssueToken = false }
                } else {
                    Picker("Rolle", selection: $issueRole) {
                        Text("Gerät (Client)").tag(RelayRole.client)
                        Text("Rechner (Host)").tag(RelayRole.host)
                    }
                    TextField("Name", text: $issueLabel)
                    Picker("Gültigkeit", selection: $issueLifetime) {
                        Text("15 Minuten").tag(900.0)
                        Text("1 Stunde").tag(3600.0)
                        Text("24 Stunden").tag(86_400.0)
                    }
                    Button("Ausstellen") {
                        let role = issueRole, label = issueLabel
                        let seconds = issueLifetime
                        Task {
                            busy = true
                            defer { busy = false }
                            do {
                                issued = try await client.issueToken(
                                    role: role,
                                    label: label,
                                    lifetime: .seconds(Int64(seconds))
                                )
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .disabled(busy)
                }
            }
            .navigationTitle("Token ausstellen")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Helpers

    private var selfKey: Data { client.publicKeyData }

    private func resetIssue() {
        issued = nil
        issueRole = .client
        issueLabel = ""
        issueLifetime = 900
    }

    private func act(_ action: @escaping () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Ein Rechner, der auf Freigabe wartet.
private struct PendingHostRow: View {
    let host: PendingHostInfo
    let approve: () -> Void
    let reject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(host.label.isEmpty ? host.remote : host.label)
                .font(.body)
            if !host.label.isEmpty {
                Text(host.remote).font(.footnote).foregroundStyle(.secondary)
            }
            if !host.software.isEmpty {
                Text(host.software).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    approve()
                } label: {
                    Label("Freigeben", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                Button {
                    reject()
                } label: {
                    Label("Ablehnen", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 2)
    }
}

/// Ein registriertes Gerät.
private struct KeyRow: View {
    let key: RegisteredDeviceInfo
    let isSelf: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(key.label.isEmpty ? "(ohne Namen)" : key.label)
                HStack(spacing: 6) {
                    Text(key.role == .host ? "Rechner" : "Gerät")
                    if key.online {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text("online")
                    } else {
                        Text("offline")
                    }
                    if let added = key.addedAt {
                        Text("seit \(added.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if isSelf {
                Spacer()
                Text("dieses Gerät")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}