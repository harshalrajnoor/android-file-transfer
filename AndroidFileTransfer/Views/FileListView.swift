import SwiftUI
import UniformTypeIdentifiers

struct FileListView: View {
    @Bindable var appState: AppState

    var body: some View {
        Table(of: AndroidFileItem.self, selection: $appState.selectedItemIDs, sortOrder: $appState.tableSortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 8) {
                    FileThumbnailView(
                        item: item,
                        appState: appState,
                        size: CGSize(width: 22, height: 22),
                        cornerRadius: 4,
                        showTextThumbnails: false,
                        symbolFontSize: 14
                    )
                    Text(item.name)
                        .lineLimit(1)
                    if let target = item.symlinkTarget {
                        Text("→ \(target)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onDrag {
                    AndroidDragProviderFactory.makeItemProvider(for: item, appState: appState)
                }
            }
            .width(min: 220, ideal: 340)

            TableColumn("Date Modified", value: \.sortableModifiedDate) { item in
                Text(item.modifiedDate.map { Self.dateFormatter.string(from: $0) } ?? "--")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            .width(min: 130, ideal: 165)

            TableColumn("Size", value: \.sortableSize) { item in
                Text(item.formattedSize)
                    .foregroundStyle(.secondary)
                    .font(.callout.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 75, ideal: 95)

            TableColumn("Kind", value: \.kindDescription) { item in
                Text(item.kindDescription)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .lineLimit(1)
            }
            .width(min: 100, ideal: 135)
        } rows: {
            ForEach(appState.displayedItems) { item in
                TableRow(item)
                    .contextMenu {
                        FileItemContextMenu(appState: appState, item: item)
                    }
            }
        }
        .contextMenu(forSelectionType: AndroidFileItem.ID.self) { selectedIDs in
            if selectedIDs.isEmpty {
                Button("Paste from Mac (⌘V)") {
                    appState.pasteFromClipboard()
                }
                Button("Clear Mac Clipboard") {
                    appState.clearMacClipboard()
                }
                Button("New Folder...") {
                    appState.promptNewFolder()
                }
                Menu("Sort By") {
                    SortMenuContent(appState: appState)
                }
                Button("Refresh") {
                    Task { await appState.refreshCurrentDirectory() }
                }
            } else if let firstID = selectedIDs.first,
                      let firstItem = appState.displayedItems.first(where: { $0.id == firstID }) {
                FileItemContextMenu(appState: appState, item: firstItem)
            }
        } primaryAction: { selectedIDs in
            if let firstID = selectedIDs.first,
               let item = appState.displayedItems.first(where: { $0.id == firstID }) {
                appState.openItem(item)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            appState.handleDroppedFileURLs(urls)
            return true
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

struct FileGridView: View {
    @Bindable var appState: AppState

    private let columns = [
        GridItem(.adaptive(minimum: 118, maximum: 144), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(appState.displayedItems) { item in
                    let isSelected = appState.selectedItemIDs.contains(item.id)
                    VStack(spacing: 8) {
                        FileThumbnailView(
                            item: item,
                            appState: appState,
                            size: CGSize(width: 92, height: 70),
                            cornerRadius: 7,
                            showTextThumbnails: true,
                            symbolFontSize: 36
                        )

                        Text(item.name)
                            .font(.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                    .onTapGesture(count: 2) {
                        appState.selectedItemIDs = [item.id]
                        appState.openItem(item)
                    }
                    .onTapGesture(count: 1) {
                        if NSEvent.modifierFlags.contains(.command) {
                            if isSelected {
                                appState.selectedItemIDs.remove(item.id)
                            } else {
                                appState.selectedItemIDs.insert(item.id)
                            }
                        } else {
                            appState.selectedItemIDs = [item.id]
                        }
                    }
                    .onDrag {
                        AndroidDragProviderFactory.makeItemProvider(for: item, appState: appState)
                    }
                    .contextMenu {
                        FileItemContextMenu(appState: appState, item: item)
                    }
                }
            }
            .padding(16)
        }
        .background(Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.selectedItemIDs.removeAll()
        }
        .contextMenu {
            Button("Paste from Mac (⌘V)") {
                appState.pasteFromClipboard()
            }
            Button("Clear Mac Clipboard") {
                appState.clearMacClipboard()
            }
            Button("New Folder...") {
                appState.promptNewFolder()
            }
            Menu("Sort By") {
                SortMenuContent(appState: appState)
            }
            Button("Refresh") {
                Task { await appState.refreshCurrentDirectory() }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            appState.handleDroppedFileURLs(urls)
            return true
        }
    }
}

struct FileItemContextMenu: View {
    @Bindable var appState: AppState
    let item: AndroidFileItem

    var body: some View {
        Button(item.isDirectory ? "Open Folder" : "Preview in App") {
            appState.openItem(item)
        }
        if !item.isDirectory {
            Button("Open in External App...") {
                Task { await appState.previewItemOnMac(item) }
            }
        }
        Divider()
        Button("Copy to Clipboard (⌘C)") {
            if !appState.selectedItemIDs.contains(item.id) {
                appState.selectedItemIDs = [item.id]
            }
            appState.copySelectedToClipboard()
        }
        Button("Save to Mac...") {
            if !appState.selectedItemIDs.contains(item.id) {
                appState.selectedItemIDs = [item.id]
            }
            appState.downloadSelectedViaSavePanel()
        }
        Button("Paste from Mac Here (⌘V)") {
            appState.pasteFromClipboard()
        }
        Divider()
        Button("Rename...") {
            appState.promptRename(item)
        }
        Button("Copy Android Path") {
            if !appState.selectedItemIDs.contains(item.id) {
                appState.selectedItemIDs = [item.id]
            }
            appState.copySelectedPathsText()
        }
        Divider()
        Button("Delete", role: .destructive) {
            if !appState.selectedItemIDs.contains(item.id) {
                appState.selectedItemIDs = [item.id]
            }
            appState.promptDeleteSelected()
        }
    }
}

/// Provides `NSItemProvider` file representations so dragging an Android item to Finder pulls it via `TransferManager`.
enum AndroidDragProviderFactory {
    private final class SingleFlightPull: @unchecked Sendable {
        private let lock = NSLock()
        private var activeTask: Task<URL, Error>?

        func runOnce(operation: @escaping @Sendable () async throws -> URL) -> Task<URL, Error> {
            lock.lock()
            defer { lock.unlock() }
            if let existing = activeTask {
                return existing
            }
            let created = Task {
                try await operation()
            }
            activeTask = created
            return created
        }
    }

    @MainActor
    static func makeItemProvider(for item: AndroidFileItem, appState: AppState) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = item.name

        guard let serial = appState.selectedDevice?.serial else {
            return provider
        }

        let transferManager = appState.transferManager
        let stagingDir = appState.clipboardManager.createFreshStagingFolder()
        let singleFlight = SingleFlightPull()

        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.data.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            let sharedTask = singleFlight.runOnce {
                let urls = try await transferManager.pullItemsAndWait(
                    items: [item],
                    toLocalDirectory: stagingDir,
                    serial: serial
                )
                guard let url = urls.first else {
                    throw ADBError.commandFailed(exitCode: 1, message: "Pulled file missing.")
                }
                return url
            }

            let waitTask = Task {
                do {
                    let url = try await sharedTask.value
                    completion(url, false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }

            let progress = Progress(totalUnitCount: 1)
            progress.cancellationHandler = {
                sharedTask.cancel()
                waitTask.cancel()
            }
            return progress
        }

        return provider
    }
}
