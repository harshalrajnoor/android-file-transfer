import SwiftUI

struct WirelessConnectSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var pairEndpoint = ""
    @State private var pairCode = ""
    @State private var connectEndpoint = ""
    @State private var isBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Wireless ADB Connection", systemImage: "wifi")
                    .font(.title3.bold())
                Spacer()
                Button {
                    Task { await appState.refreshMDNSServices() }
                } label: {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
                .disabled(isBusy)
            }

            Text("On Android 11+, enable Developer Options → Wireless Debugging on the same Wi-Fi network.")
                .font(.callout)
                .foregroundStyle(.secondary)

            // Discovered mDNS Services
            GroupBox("Discovered on Local Network") {
                if appState.mdnsServices.isEmpty {
                    HStack {
                        Text("No wireless ADB services discovered yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(6)
                } else {
                    VStack(spacing: 6) {
                        ForEach(appState.mdnsServices) { service in
                            HStack {
                                Image(systemName: service.isPairingService ? "lock.shield" : "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(service.instanceName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(service.endpoint) • \(service.isPairingService ? "Pairing" : "Connect")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if service.isPairingService {
                                    Button("Use for Pairing") {
                                        pairEndpoint = service.endpoint
                                    }
                                    .controlSize(.small)
                                } else {
                                    Button("Connect") {
                                        connectEndpoint = service.endpoint
                                        Task {
                                            isBusy = true
                                            _ = await appState.connectWireless(endpoint: service.endpoint)
                                            isBusy = false
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(isBusy)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(4)
                }
            }

            // Pair New Device
            GroupBox("Pair New Device (First Time)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap \"Pair device with pairing code\" on your phone and enter:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("IP:Port (e.g. 192.168.1.42:37123)", text: $pairEndpoint)
                            .textFieldStyle(.roundedBorder)
                        TextField("6-digit Code", text: $pairCode)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        Button("Pair") {
                            Task {
                                isBusy = true
                                _ = await appState.pairWireless(endpoint: pairEndpoint, code: pairCode)
                                isBusy = false
                            }
                        }
                        .disabled(isBusy || pairEndpoint.isEmpty || pairCode.isEmpty)
                    }
                }
                .padding(4)
            }

            // Direct Connect
            GroupBox("Connect to Already-Paired Device") {
                HStack(spacing: 8) {
                    TextField("IP:Port (e.g. 192.168.1.42:5555)", text: $connectEndpoint)
                        .textFieldStyle(.roundedBorder)
                    Button("Connect") {
                        Task {
                            isBusy = true
                            let success = await appState.connectWireless(endpoint: connectEndpoint)
                            isBusy = false
                            if success {
                                dismiss()
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || connectEndpoint.isEmpty)
                }
                .padding(4)
            }

            if let message = appState.wirelessStatusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            appState.wirelessStatusMessage = nil
            Task { await appState.refreshMDNSServices() }
        }
    }
}
