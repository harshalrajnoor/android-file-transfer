import SwiftUI

struct SidebarView: View {
    @Bindable var appState: AppState

    var body: some View {
        List(selection: Binding(
            get: { appState.selectedDeviceID },
            set: { newID in
                if let newID, let device = appState.devices.first(where: { $0.id == newID }) {
                    appState.selectDevice(device)
                }
            }
        )) {
            Section {
                if appState.devices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No devices detected", systemImage: "iphone.slash")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Plug in USB with Debugging enabled or connect via Wi-Fi.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(appState.devices) { device in
                        let isEjected = appState.isDeviceEjected(device)
                        DeviceRowView(
                            device: device,
                            isEjected: isEjected,
                            onDisconnect: {
                                appState.requestSafeDisconnect(device)
                            },
                            onReconnect: {
                                appState.selectDevice(device)
                            }
                        )
                        .tag(device.id)
                        .contextMenu {
                            if isEjected {
                                Button("Reconnect Device") {
                                    appState.selectDevice(device)
                                }
                            } else {
                                Button("Safely Disconnect / Eject") {
                                    appState.requestSafeDisconnect(device)
                                }
                            }
                            if device.connectionType == .wired && device.state.isReady && !isEjected {
                                Divider()
                                Button("Switch to Wireless ADB (Port 5555)") {
                                    Task { await appState.enableWirelessForUSBDevice(device) }
                                }
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Devices")
                    Spacer()
                    Button {
                        Task { await appState.refreshDevices() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .help("Refresh Devices")
                }
            }

            if let device = appState.selectedDevice, device.state.isReady {
                Section("Quick Locations") {
                    ForEach(AndroidQuickLocation.defaults) { location in
                        Button {
                            Task { await appState.loadDirectory(location.path, recordHistory: true) }
                        } label: {
                            HStack {
                                Label(location.title, systemImage: location.symbolName)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)
                        .foregroundStyle(
                            ADBParser.normalizePath(appState.currentPath) == location.path
                            ? Color.accentColor
                            : Color.primary
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Divider()
                HStack(spacing: 8) {
                    Button {
                        appState.isWirelessSheetPresented = true
                    } label: {
                        Label("Wireless ADB", systemImage: "wifi.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    if appState.transferManager.activeCount > 0 {
                        Button {
                            appState.isTransfersSheetVisible = true
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("\(appState.transferManager.activeCount)")
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .buttonStyle(.bordered)
                        .help("View Active Transfers")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .background(.bar)
        }
    }
}

private struct DeviceRowView: View {
    let device: ADBDevice
    let isEjected: Bool
    let onDisconnect: () -> Void
    let onReconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "smartphone")
                    .font(.title2)
                    .foregroundStyle(device.state.isReady && !isEjected ? .primary : .secondary)

                Image(systemName: device.connectionType.symbolName)
                    .font(.system(size: 10, weight: .bold))
                    .padding(2)
                    .background(.background, in: Circle())
                    .foregroundStyle(isEjected ? Color.secondary : (device.connectionType == .wireless ? Color.blue : Color.green))
                    .offset(x: 4, y: 2)
            }
            .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isEjected ? .secondary : .primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isEjected {
                        Button(action: onReconnect) {
                            Image(systemName: "arrow.clockwise.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Reconnect \(device.displayName)")
                    } else {
                        Button(action: onDisconnect) {
                            Image(systemName: "eject.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Safely Disconnect \(device.displayName)")
                    }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(isEjected ? "\(device.connectionType.label) • Safe to unplug" : "\(device.connectionType.label) • \(device.state.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        if isEjected { return .gray }
        switch device.state {
        case .device: return .green
        case .unauthorized, .authorizing: return .orange
        case .offline, .noPermissions, .unknown: return .red
        }
    }
}
