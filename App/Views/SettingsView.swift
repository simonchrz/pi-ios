import PiKit
import SwiftUI

struct SettingsView: View {
    @Environment(PiClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            Section("Relay") {
                LabeledContent("Adresse", value: client.relayURL?.absoluteString ?? "–")
                LabeledContent("Status", value: statusText)
                Button("Neu verbinden") { client.reconnectNow() }
            }
            Section {
                LabeledContent("Relay", value: client.relaySoftware.isEmpty ? "–" : client.relaySoftware)
                LabeledContent("App", value: client.appVersion)
                LabeledContent("Protokoll", value: "v1alpha1")
                LabeledContent("Größter Frame", value: frameText)
            } header: {
                Text("Diagnose")
            } footer: {
                Text("Hilft zu verstehen, warum eine Verbindung nicht klappt: Relay und App reden hier direkt übereinander.")
            }
            Section {
                Text(client.publicKeyText)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text("Schlüssel dieses Geräts")
            } footer: {
                Text("So erscheint das Gerät in `pirc-relay list`.")
            }
            Section {
                Button("Vom Relay abmelden", role: .destructive) { confirmUnpair = true }
            } footer: {
                Text("Entfernt dieses Gerät aus dem Relay und löscht den Schlüssel. Danach brauchst du einen neuen Kopplungs-Link.")
            }
            if client.isPaired {
                RelayAdminView()
            }
        }
        .navigationTitle("Einstellungen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
        }
        .confirmationDialog("Wirklich abmelden?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Abmelden", role: .destructive) {
                Task {
                    await client.unpair()
                    dismiss()
                }
            }
        }
    }

    private var frameText: String {
        let bytes = client.maxFrameBytes
        guard bytes > 0 else { return "–" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }

    private var statusText: String {
        switch client.state {
        case .idle: "Getrennt"
        case .connecting: "Verbinde…"
        case .ready: "Verbunden"
        case .offline(let reason): "Offline: \(reason)"
        case .refused(let reason): "Abgelehnt: \(reason)"
        }
    }
}
