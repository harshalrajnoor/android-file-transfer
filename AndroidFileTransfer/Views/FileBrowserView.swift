import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileBrowserView: View {
    @Bindable var appState: AppState
    let device: ADBDevice

    @State private var isDropTargeted = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            BreadcrumbBar(appState: appState)
            Divider()

            HStack(spacing: 0) {
                ZStack {
                    if let error = appState.directoryError {
                        ContentUnavailableView {
                            Label("Unable to Open Folder", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("Retry") {
                                Task { await appState.refreshCurrentDirectory() }
                            }
                            Button("Go to Internal Storage") {
                                Task { await appState.loadDirectory("/sdcard", recordHistory: true) }
                            }
                        }
                    } else if appState.isLoadingDirectory && appState.rawItems.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Loading \(appState.currentPath)...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if appState.displayedItems.isEmpty {
                        ContentUnavailableView {
                            Label(
                                appState.searchQuery.isEmpty ? "Folder is Empty" : "No Matching Files",
                                systemImage: appState.searchQuery.isEmpty ? "folder" : "magnifyingglass"
                            )
                        } description: {
                            Text(
                                appState.searchQuery.isEmpty
                                ? "Drag files from Finder or press ⌘V to paste files here."
                                : "Try clearing your search filter."
                            )
                        } actions: {
                            if !appState.searchQuery.isEmpty {
                                Button("Clear Search") {
                                    appState.searchQuery = ""
                                }
                            } else {
                                Button("Paste from Clipboard (⌘V)") {
                                    appState.pasteFromClipboard()
                                }
                                Button("Copy Files from Mac...") {
                                    appState.uploadViaOpenPanel()
                                }
                            }
                        }
                    } else {
                        Group {
                            switch appState.viewMode {
                            case .list:
                                FileListView(appState: appState)
                            case .grid:
                                FileGridView(appState: appState)
                            }
                        }
                    }

                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "arrow.up.doc.fill")
                                        .font(.system(size: 36))
                                        .foregroundStyle(Color.accentColor)
                                    Text("Drop to Copy to \(appState.currentPath)")
                                        .font(.headline)
                                }
                                .padding(20)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDropProviders(providers)
                }

                if appState.isPreviewPaneVisible {
                    Divider()
                    FilePreviewInspectorView(appState: appState)
                }
            }

            Divider()
            HStack {
                Text("\(appState.displayedItems.count) item\(appState.displayedItems.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !appState.selectedItems.isEmpty {
                    Text("• \(appState.selectedItems.count) selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    SortMenuContent(appState: appState)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text("\(appState.sortField.rawValue): \(appState.sortField.directionLabel(ascending: appState.sortAscending))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Change Sort Order")

                Text("•  Space Preview  •  ⌘C / ⌘V  •  Drag & Drop")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.bar)
        }
        .navigationTitle(device.displayName)
        .navigationSubtitle(appState.currentPath)
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .searchable(text: $appState.searchQuery, placement: .toolbar, prompt: "Filter folder")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    appState.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!appState.canGoBack)
                .help("Back")

                Button {
                    appState.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!appState.canGoForward)
                .help("Forward")

                Button {
                    appState.goUp()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(!appState.canGoUp)
                .help("Enclosing Folder")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Picker("View", selection: $appState.viewMode) {
                    ForEach(BrowserViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbolName)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Switch between List and Grid view")

                Menu {
                    SortMenuContent(appState: appState)
                    Divider()
                    Toggle("Show Hidden Files", isOn: $appState.showHiddenFiles)
                } label: {
                    Label("Sort & Options", systemImage: "arrow.up.arrow.down.circle")
                }
                .help("Sort by \(appState.sortField.rawValue) (\(appState.sortField.directionLabel(ascending: appState.sortAscending)))")

                Button {
                    appState.promptNewFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("New Folder (⇧⌘N)")

                Button {
                    appState.copySelectedToClipboard()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .disabled(appState.selectedItems.isEmpty)
                .help("Copy Selected to Clipboard (⌘C)")

                Button {
                    appState.pasteFromClipboard()
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .help("Paste Files from Mac (⌘V)")

                Button {
                    appState.clearMacClipboard()
                } label: {
                    Label("Clear Clipboard", systemImage: "eraser")
                }
                .help("Clear Mac Clipboard (⇧⌘X)")

                Button {
                    appState.isPreviewPaneVisible.toggle()
                } label: {
                    Label("Preview Pane", systemImage: "sidebar.right")
                }
                .help("Toggle In-App Preview Pane (⌥⌘P)")

                Button {
                    appState.uploadViaOpenPanel()
                } label: {
                    Label("Upload", systemImage: "square.and.arrow.up")
                }
                .help("Copy Files from Mac... (⌘U)")

                Button {
                    appState.downloadSelectedViaSavePanel()
                } label: {
                    Label("Download", systemImage: "square.and.arrow.down")
                }
                .disabled(appState.selectedItems.isEmpty)
                .help("Save Selected to Mac... (⌘D)")

                Button {
                    Task { await appState.refreshCurrentDirectory() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh (⌘R)")
            }
        }
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var collectedURLs: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    collectedURLs.append(url)
                }
            }
            if !collectedURLs.isEmpty {
                appState.handleDroppedFileURLs(collectedURLs)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Ignore shortcuts while typing in search field, path bar, or alert text fields
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            if appState.isBlockingModalPresented {
                return event
            }

            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers.isEmpty else { return event }

            // Spacebar toggles Quick Preview in both List and Grid views
            if event.keyCode == 49 {
                if appState.previewingItem != nil {
                    appState.previewingItem = nil
                    return nil
                }
                if appState.selectedItems.count == 1,
                   let selected = appState.selectedItems.first,
                   !selected.isDirectory {
                    appState.openInAppPreview(selected)
                    return nil
                }
            }

            // Left / Right arrow keys step through files while modal preview is open
            if appState.previewingItem != nil {
                if event.keyCode == 123 {
                    appState.stepPreview(by: -1)
                    return nil
                }
                if event.keyCode == 124 {
                    appState.stepPreview(by: 1)
                    return nil
                }
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

/// Reusable sort options menu shared across toolbar, context menus, footer, and menu bar.
struct SortMenuContent: View {
    @Bindable var appState: AppState

    var body: some View {
        ForEach(FileSortField.allCases) { field in
            Button {
                appState.setSort(field: field)
            } label: {
                HStack {
                    if appState.sortField == field {
                        Image(systemName: "checkmark")
                    }
                    Text(field.rawValue)
                    if appState.sortField == field {
                        Text("(\(field.directionLabel(ascending: appState.sortAscending)))")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        Divider()

        Button {
            appState.sortAscending = true
        } label: {
            HStack {
                if appState.sortAscending {
                    Image(systemName: "checkmark")
                }
                Text("Ascending (\(appState.sortField.directionLabel(ascending: true)))")
            }
        }

        Button {
            appState.sortAscending = false
        } label: {
            HStack {
                if !appState.sortAscending {
                    Image(systemName: "checkmark")
                }
                Text("Descending (\(appState.sortField.directionLabel(ascending: false)))")
            }
        }

        Divider()

        Toggle("Keep Folders on Top", isOn: $appState.keepFoldersOnTop)
    }
}
