import SwiftUI
import AppKit

struct SettingsView: View {
    @Bindable var appState: AppState
    @AppStorage("customADBPath") private var customADBPath: String = ""

    var body: some View {
        Form {
            Section("Android Debug Bridge (ADB)") {
                LabeledContent("Active ADB Binary") {
                    Text(appState.adbPath ?? "Not found")
                        .font(.callout.monospaced())
                        .foregroundStyle(appState.adbPath == nil ? .red : .secondary)
                        .textSelection(.enabled)
                }

                HStack {
                    TextField("Custom adb path (optional)", text: $customADBPath)
                        .textFieldStyle(.roundedBorder)
                    Button("Browse...") {
                        chooseADBBinary()
                    }
                    if !customADBPath.isEmpty {
                        Button("Reset") {
                            customADBPath = ""
                            Task { await appState.refreshDevices() }
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Restart ADB Server") {
                        Task { await appState.restartADBServer() }
                    }
                }
            }

            Section("Clipboard & Cache") {
                HStack {
                    Text("Mac System Clipboard")
                    Spacer()
                    Button("Clear Mac Clipboard") {
                        appState.clearMacClipboard()
                    }
                }

                HStack {
                    Text("Staging Directory")
                    Spacer()
                    Button("Clean Up Staging Cache") {
                        appState.clipboardManager.cleanupOldStagingFolders(maxAgeSeconds: 0)
                        appState.showBanner("Cleaned temporary clipboard staging files.")
                    }
                }

                HStack {
                    Text("Thumbnail & Preview Cache")
                    Spacer()
                    Button("Clear Thumbnail Cache") {
                        appState.thumbnailService.clearAllCaches()
                        appState.showBanner("Cleared cached thumbnails and previews.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 290)
    }

    private func chooseADBBinary() {
        let panel = NSOpenPanel()
        panel.title = "Select adb Executable"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            customADBPath = url.path
            Task { await appState.refreshDevices() }
        }
    }
}
