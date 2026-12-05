import SwiftUI

struct DeviceStatusEmptyView: View {
    @Bindable var appState: AppState
    let selectedDevice: ADBDevice?

    var body: some View {
        VStack(spacing: 18) {
            if let device = selectedDevice {
                switch device.state {
                case .unauthorized, .authorizing:
                    Image(systemName: "lock.iphone")
                        .font(.system(size: 52))
                        .foregroundStyle(.orange)
                    Text("Allow USB Debugging on \(device.displayName)")
                        .font(.title2.bold())
                    Text("Check your Android phone screen and tap \"Allow\" on the USB debugging authorization prompt.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    Button("Check Again") {
                        Task { await appState.refreshDevices() }
                    }
                    .buttonStyle(.borderedProminent)

                case .offline, .noPermissions, .unknown:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 52))
                        .foregroundStyle(.red)
                    Text("\(device.displayName) is \(device.state.label)")
                        .font(.title2.bold())
                    Text("Try reconnecting the USB cable, toggling USB Debugging off and on, or reconnecting over Wi-Fi.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    HStack(spacing: 12) {
                        Button("Refresh") {
                            Task { await appState.refreshDevices() }
                        }
                        .buttonStyle(.borderedProminent)
                        if device.connectionType == .wireless {
                            Button("Disconnect") {
                                Task { await appState.disconnectWireless(device) }
                            }
                        }
                    }

                case .device:
                    EmptyView()
                }
            } else {
                Image(systemName: "apps.iphone")
                    .font(.system(size: 54))
                    .foregroundStyle(.secondary)

                Text("Connect an Android Device")
                    .font(.title2.bold())

                VStack(alignment: .leading, spacing: 10) {
                    Label("Wired (USB): Enable Developer Options → USB Debugging on your phone and plug in via USB.", systemImage: "cable.connector")
                    Label("Wireless (Wi-Fi): Enable Wireless Debugging on your phone and pair or connect over Wi-Fi.", systemImage: "wifi")
                    Label("Click a connected device in the sidebar to browse files and copy/paste with Finder.", systemImage: "doc.on.doc")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 480, alignment: .leading)
                .padding()
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 12) {
                    Button {
                        appState.isWirelessSheetPresented = true
                    } label: {
                        Label("Connect Wireless Device...", systemImage: "wifi")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        Task { await appState.refreshDevices() }
                    } label: {
                        Label("Refresh Devices", systemImage: "arrow.clockwise")
                    }

                    Button {
                        Task { await appState.restartADBServer() }
                    } label: {
                        Label("Restart ADB", systemImage: "bolt.horizontal.circle")
                    }
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
