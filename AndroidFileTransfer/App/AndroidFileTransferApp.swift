import SwiftUI
import AppKit

@main
struct AndroidFileTransferApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(appState: appState)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear {
                    appState.startMonitoring()
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Folder") {
                    appState.promptNewFolder()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(appState.selectedDevice?.state.isReady != true)

                Divider()

                Button("Connect Wireless Device...") {
                    appState.isWirelessSheetPresented = true
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Copy") {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.copy(nil)
                    } else {
                        appState.copySelectedToClipboard()
                    }
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(!isTextInputFocused && appState.selectedItems.isEmpty)

                Button("Paste") {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.paste(nil)
                    } else {
                        appState.pasteFromClipboard()
                    }
                }
                .keyboardShortcut("v", modifiers: .command)
                .disabled(!isTextInputFocused && appState.selectedDevice?.state.isReady != true)

                Button("Select All") {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.selectAll(nil)
                    } else {
                        appState.selectAllDisplayed()
                    }
                }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(!isTextInputFocused && appState.displayedItems.isEmpty)

                Divider()

                Button("Delete Selected") {
                    appState.promptDeleteSelected()
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(isTextInputFocused || appState.selectedItems.isEmpty)

                Divider()

                Button("Clear Mac Clipboard") {
                    appState.clearMacClipboard()
                }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            }

            CommandMenu("Device") {
                Button("Refresh Devices & Folder") {
                    Task {
                        await appState.refreshDevices()
                        await appState.refreshCurrentDirectory()
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Copy Files from Mac...") {
                    appState.uploadViaOpenPanel()
                }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(appState.selectedDevice?.state.isReady != true)

                Button("Save Selected to Mac...") {
                    appState.downloadSelectedViaSavePanel()
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(appState.selectedItems.isEmpty)

                Divider()

                Button("Preview Selected in App") {
                    appState.toggleQuickPreview()
                }
                .disabled(isTextInputFocused || appState.selectedItems.count != 1 || appState.selectedItems.first?.isDirectory == true)

                Button(appState.isPreviewPaneVisible ? "Hide Preview Pane" : "Show Preview Pane") {
                    appState.isPreviewPaneVisible.toggle()
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(appState.selectedDevice?.state.isReady != true)

                Button("Show Hidden Files") {
                    appState.showHiddenFiles.toggle()
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            }

            CommandMenu("View") {
                Button("as List") {
                    appState.viewMode = .list
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("as Grid") {
                    appState.viewMode = .grid
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()

                Menu("Sort By") {
                    SortMenuContent(appState: appState)
                }

                Divider()

                Button(appState.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files") {
                    appState.showHiddenFiles.toggle()
                }

                Button(appState.isPreviewPaneVisible ? "Hide Preview Pane" : "Show Preview Pane") {
                    appState.isPreviewPaneVisible.toggle()
                }
            }
        }

        Settings {
            SettingsView(appState: appState)
        }
    }

    private var isTextInputFocused: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }
}
