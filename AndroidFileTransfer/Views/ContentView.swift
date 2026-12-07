import SwiftUI

struct ContentView: View {
    @Bindable var appState: AppState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(appState: appState)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if let adbError = appState.adbErrorBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text(adbError)
                            .font(.callout)
                            .lineLimit(2)
                        Spacer()
                        SettingsLink {
                            Text("Settings")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.red.opacity(0.12))
                    Divider()
                }

                if let device = appState.selectedDevice {
                    if device.state.isReady {
                        FileBrowserView(appState: appState, device: device)
                    } else {
                        DeviceStatusEmptyView(appState: appState, selectedDevice: device)
                    }
                } else {
                    DeviceStatusEmptyView(appState: appState, selectedDevice: nil)
                }

                if let banner = appState.statusBanner {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.secondary)
                        Text(banner)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            appState.statusBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
                }

                if !appState.transferManager.tasks.isEmpty {
                    TransferQueueBar(appState: appState)
                }
            }
        }
        .sheet(isPresented: $appState.isWirelessSheetPresented) {
            WirelessConnectSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isTransfersSheetVisible) {
            TransferQueueSheet(appState: appState)
        }
        .sheet(
            isPresented: Binding(
                get: { appState.previewingItem != nil },
                set: { if !$0 { appState.previewingItem = nil } }
            )
        ) {
            if let item = appState.previewingItem {
                FilePreviewModalView(appState: appState, item: item)
            }
        }
        .alert("New Folder", isPresented: $appState.isNewFolderAlertPresented) {
            TextField("Folder Name", text: $appState.newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { await appState.createNewFolder() }
            }
        } message: {
            Text("Create a new folder inside \(appState.currentPath)")
        }
        .alert(
            "Rename Item",
            isPresented: Binding(
                get: { appState.itemBeingRenamed != nil },
                set: { if !$0 { appState.itemBeingRenamed = nil } }
            )
        ) {
            TextField("Name", text: $appState.renameInputText)
            Button("Cancel", role: .cancel) {
                appState.itemBeingRenamed = nil
            }
            Button("Rename") {
                Task { await appState.commitRename() }
            }
        } message: {
            if let item = appState.itemBeingRenamed {
                Text("Enter a new name for \"\(item.name)\"")
            }
        }
        .confirmationDialog(
            "Delete Selected Items?",
            isPresented: $appState.isDeleteConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task { await appState.commitDelete() }
            }
            Button("Cancel", role: .cancel) {
                appState.itemsPendingDeletion = []
            }
        } message: {
            let count = appState.itemsPendingDeletion.count
            Text("Permanently delete \(count) item\(count == 1 ? "" : "s") from your Android device? This cannot be undone.")
        }
        .confirmationDialog(
            "Transfers In Progress",
            isPresented: $appState.isDisconnectConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Cancel Transfers & Disconnect", role: .destructive) {
                if let device = appState.devicePendingDisconnect {
                    appState.devicePendingDisconnect = nil
                    Task { await appState.performSafeDisconnect(device, cancelActiveTransfers: true) }
                }
            }
            Button("Keep Connected", role: .cancel) {
                appState.devicePendingDisconnect = nil
            }
        } message: {
            if let device = appState.devicePendingDisconnect {
                let count = appState.transferManager.activeTasks(for: device.serial).count
                Text("\(count) file transfer\(count == 1 ? "" : "s") are currently active for \(device.displayName). Disconnecting now will cancel them and remove incomplete downloads to prevent corrupted files.")
            }
        }
    }
}
