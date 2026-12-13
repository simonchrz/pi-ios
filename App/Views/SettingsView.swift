import Observation
import PiKit
import SwiftUI

struct SettingsView: View {
    @Environment(PiClient.self) private var client
    @Environment(PiSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false

    var body: some View {
        @Bindable var settings = settings
        return Form {
            Section("Relay") {
                LabeledContent("Adresse", value: client.relayURL?.absoluteString ?? "–")
                LabeledContent("Status", value: statusText)
                Button("Neu verbinden") { client.reconnectNow() }
            }
            ConnectionHealthView(health: client.connectionHealth)
            Section {
                Toggle("Live Activity", isOn: $settings.liveActivityEnabled)
                Toggle("In der App", isOn: $settings.inAppNotificationsEnabled)
                Toggle("Push", isOn: $settings.pushNotificationsEnabled)
            } header: {
                Text("Benachrichtigungen & Live Activity")
            } footer: {
                Text("Live Activity zeigt den Status in der Dynamic Island und auf dem Sperrbildschirm. „In der App“ meldet, solange die App läuft oder kürzlich im Hintergrund war; „Push“ auch, wenn die App geschlossen ist.")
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
        .task { await client.refreshGatewayHealth() }
        .refreshable { await client.refreshGatewayHealth() }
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

/// Der Bereich „Verbindung“ in den Einstellungen: Latenz, Gateway-Gesundheit
/// und (bei lokalem Relay) die Heimnetz-Erreichbarkeit. Eigene View über dem
/// `ConnectionHealth`-Schnappschuss, damit die Render-Tests jeden Zustand
/// durch SwiftUI jagen können, ohne einen gekoppelten Client zu brauchen.
struct ConnectionHealthView: View {
    let health: ConnectionHealth

    var body: some View {
        Section {
            LabeledContent("Latenz", value: latencyText)
            LabeledContent("Gateway", value: gatewayText)
            if health.relayIsLocal {
                LabeledContent("Heimnetz", value: homeText)
            }
        } header: {
            Text("Verbindung")
        } footer: {
            Text("Latenz aus dem Relay-Ping; Gateway ist der Push-Dienst. Zum Neu prüfen nach unten ziehen.")
        }
    }

    private var latencyText: String {
        guard let ms = health.latencyMillis else { return "–" }
        return "\(ms) ms"
    }

    private var gatewayText: String {
        switch health.gateway {
        case .notConfigured: "nicht eingerichtet"
        case .healthy: "OK"
        case .unhealthy(let status): "Fehler (\(status))"
        case .unreachable: "nicht erreichbar"
        case .unknown: "–"
        }
    }

    private var homeText: String {
        guard health.network != nil else { return "–" }
        return health.isHomeReachable ? "erreichbar" : "nicht erreichbar"
    }
}
