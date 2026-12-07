import AppKit
import Foundation
import Observation

enum BrowserViewMode: String, CaseIterable, Identifiable {
    case list = "List"
    case grid = "Grid"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        }
    }
}

enum FileSortField: String, CaseIterable, Identifiable {
    case name = "Name"
    case modified = "Date Modified"
    case size = "Size"
    case kind = "Kind"
    case fileExtension = "File Extension"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .name: return "textformat.abc"
        case .modified: return "calendar"
        case .size: return "internaldrive"
        case .kind: return "doc"
        case .fileExtension: return "tag"
        }
    }

    var defaultAscending: Bool {
        switch self {
        case .name, .kind, .fileExtension:
            return true
        case .modified, .size:
            return false
        }
    }

    func directionLabel(ascending: Bool) -> String {
        switch self {
        case .modified:
            return ascending ? "Oldest First" : "Newest First"
        case .size:
            return ascending ? "Smallest First" : "Largest First"
        case .name, .kind, .fileExtension:
            return ascending ? "A → Z" : "Z → A"
        }
    }
}

/// Central observable state for devices, file browser navigation, selection, clipboard, and transfers.
@MainActor
@Observable
final class AppState {
    let adbClient = ADBClient()
    let transferManager: TransferManager
    let clipboardManager = ClipboardManager()
    let thumbnailService: ThumbnailService

    // Environment
    var adbPath: String?
    var adbErrorBanner: String?

    // Devices & Wireless Discovery
    var devices: [ADBDevice] = []
    var selectedDeviceID: String?
    var ejectedDeviceSerials: Set<String> = []
    var mdnsServices: [MDNSService] = []
    var isWirelessSheetPresented = false
    var wirelessStatusMessage: String?
    var devicePendingDisconnect: ADBDevice?
    var isDisconnectConfirmPresented = false

    // File Browser
    var currentPath: String = "/sdcard"
    var backHistory: [String] = []
    var forwardHistory: [String] = []
    var rawItems: [AndroidFileItem] = []
    var selectedItemIDs: Set<String> = []
    var isLoadingDirectory = false
    var directoryError: String?

    // Browser Display Options
    var searchQuery: String = ""
    var showHiddenFiles: Bool = false
    var keepFoldersOnTop: Bool = true
    var viewMode: BrowserViewMode = .list
    var sortField: FileSortField = .name
    var sortAscending: Bool = true

    // UI Feedback & Sheets
    var statusBanner: String?
    var isTransfersSheetVisible = false
    var previewingItem: AndroidFileItem?
    var isPreviewPaneVisible = false
    var isNewFolderAlertPresented = false
    var newFolderName: String = ""
    var itemBeingRenamed: AndroidFileItem?
    var renameInputText: String = ""
    var itemsPendingDeletion: [AndroidFileItem] = []
    var isDeleteConfirmPresented = false

    private var devicePollingTask: Task<Void, Never>?
    private var directoryLoadTask: Task<Void, Never>?

    init() {
        self.transferManager = TransferManager(adbClient: adbClient)
        self.thumbnailService = ThumbnailService(adbClient: adbClient)
        self.transferManager.onDirectoryMutated = { [weak self] serial, mutatedDir in
            guard let self else { return }
            if self.selectedDeviceID == serial &&
                ADBParser.normalizePath(self.currentPath) == ADBParser.normalizePath(mutatedDir) {
                Task { await self.refreshCurrentDirectory() }
            }
        }
    }

    var selectedDevice: ADBDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    var displayedItems: [AndroidFileItem] {
        var filtered = rawItems

        if !showHiddenFiles {
            filtered = filtered.filter { !$0.isHidden }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmedQuery.isEmpty {
            filtered = filtered.filter { $0.name.lowercased().contains(trimmedQuery) }
        }

        filtered.sort { lhs, rhs in
            if keepFoldersOnTop, lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let result: ComparisonResult
            switch sortField {
            case .name:
                result = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.sortableSize == rhs.sortableSize {
                    result = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    result = lhs.sortableSize < rhs.sortableSize ? .orderedAscending : .orderedDescending
                }
            case .modified:
                let lDate = lhs.sortableModifiedDate
                let rDate = rhs.sortableModifiedDate
                if lDate == rDate {
                    result = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    result = lDate < rDate ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let kindCmp = lhs.kindDescription.localizedStandardCompare(rhs.kindDescription)
                result = kindCmp == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : kindCmp
            case .fileExtension:
                let lExt = lhs.isDirectory ? "" : lhs.fileExtension
                let rExt = rhs.isDirectory ? "" : rhs.fileExtension
                let extCmp = lExt.localizedStandardCompare(rExt)
                result = extCmp == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : extCmp
            }
            return sortAscending ? (result == .orderedAscending) : (result == .orderedDescending)
        }

        return filtered
    }

    var selectedItems: [AndroidFileItem] {
        let lookup = Dictionary(uniqueKeysWithValues: rawItems.map { ($0.id, $0) })
        return selectedItemIDs.compactMap { lookup[$0] }
    }

    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var canGoUp: Bool { ADBParser.normalizePath(currentPath) != "/" }

    // MARK: - Lifecycle & Polling

    func startMonitoring() {
        guard devicePollingTask == nil else { return }
        devicePollingTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshDevices()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                await self.refreshDevices()
            }
        }
    }

    func stopMonitoring() {
        devicePollingTask?.cancel()
        devicePollingTask = nil
    }

    func refreshDevices() async {
        adbPath = await adbClient.resolveADBPath()
        do {
            let fetched = try await adbClient.listDevices()
            adbErrorBanner = nil

            let previousSelected = selectedDevice
            devices = fetched

            // Forget ejected state once a wired device is physically unplugged
            let activeSerials = Set(fetched.map(\.serial))
            ejectedDeviceSerials = ejectedDeviceSerials.intersection(activeSerials)

            // Auto-select first ready, non-ejected device only if nothing is selected yet
            if selectedDeviceID == nil,
               let firstReady = fetched.first(where: { $0.state.isReady && !ejectedDeviceSerials.contains($0.serial) }) {
                selectDevice(firstReady)
            } else if let currentID = selectedDeviceID,
                      let updated = fetched.first(where: { $0.id == currentID }) {
                // If device transitioned from unauthorized/offline to connected, load directory
                if previousSelected?.state.isReady != true && updated.state.isReady && !ejectedDeviceSerials.contains(updated.serial) {
                    await loadDirectory(currentPath, recordHistory: false)
                }
            } else if let currentID = selectedDeviceID, !activeSerials.contains(currentID) {
                selectedDeviceID = nil
                rawItems = []
                selectedItemIDs.removeAll()
            }
        } catch {
            adbErrorBanner = error.localizedDescription
            devices = []
        }

        if isWirelessSheetPresented {
            await refreshMDNSServices()
        }
    }

    func restartADBServer() async {
        do {
            try await adbClient.restartServer()
            showBanner("Restarted ADB server.")
            await refreshDevices()
        } catch {
            showBanner("Restart ADB failed: \(error.localizedDescription)")
        }
    }

    func refreshMDNSServices() async {
        do {
            mdnsServices = try await adbClient.listMDNSServices()
        } catch {
            mdnsServices = []
        }
    }

    // MARK: - Device Selection & Wireless Actions

    func selectDevice(_ device: ADBDevice) {
        ejectedDeviceSerials.remove(device.serial)
        let changed = selectedDeviceID != device.id
        selectedDeviceID = device.id
        if changed {
            backHistory.removeAll()
            forwardHistory.removeAll()
            selectedItemIDs.removeAll()
            rawItems = []
            currentPath = "/sdcard"
        }
        if device.state.isReady {
            Task { await loadDirectory(currentPath, recordHistory: false) }
        } else {
            directoryError = nil
            rawItems = []
        }
    }

    func pairWireless(endpoint: String, code: String) async -> Bool {
        do {
            let msg = try await adbClient.pairWirelessDevice(endpoint: endpoint, pairingCode: code)
            wirelessStatusMessage = msg
            await refreshDevices()
            await refreshMDNSServices()
            return true
        } catch {
            wirelessStatusMessage = error.localizedDescription
            return false
        }
    }

    func connectWireless(endpoint: String) async -> Bool {
        do {
            let msg = try await adbClient.connectWirelessDevice(endpoint: endpoint)
            wirelessStatusMessage = msg
            await refreshDevices()
            return true
        } catch {
            wirelessStatusMessage = error.localizedDescription
            return false
        }
    }

    func disconnectWireless(_ device: ADBDevice) async {
        await performSafeDisconnect(device, cancelActiveTransfers: true)
    }

    func requestSafeDisconnect(_ device: ADBDevice) {
        let active = transferManager.activeTasks(for: device.serial)
        if !active.isEmpty {
            devicePendingDisconnect = device
            isDisconnectConfirmPresented = true
            return
        }
        Task {
            await performSafeDisconnect(device, cancelActiveTransfers: false)
        }
    }

    func performSafeDisconnect(_ device: ADBDevice, cancelActiveTransfers: Bool) async {
        if cancelActiveTransfers {
            transferManager.cancelTasks(for: device.serial)
        }

        if selectedDeviceID == device.id {
            directoryLoadTask?.cancel()
            directoryLoadTask = nil
            thumbnailService.cancelPendingThumbnails()
            previewingItem = nil
            isLoadingDirectory = false
            directoryError = nil
            selectedDeviceID = nil
            rawItems = []
            selectedItemIDs.removeAll()
            backHistory.removeAll()
            forwardHistory.removeAll()
        }

        if device.state.isReady {
            await adbClient.flushDeviceStorage(serial: device.serial)
        }

        if device.connectionType == .wireless {
            do {
                _ = try await adbClient.disconnectDevice(serial: device.serial)
                showBanner("Safely disconnected \(device.displayName).")
                await refreshDevices()
            } catch {
                showBanner("Disconnect failed: \(error.localizedDescription)")
            }
        } else {
            ejectedDeviceSerials.insert(device.serial)
            showBanner("Safely disconnected \(device.displayName). It is safe to unplug the USB cable.")
        }
    }

    func isDeviceEjected(_ device: ADBDevice) -> Bool {
        ejectedDeviceSerials.contains(device.serial)
    }

    func enableWirelessForUSBDevice(_ device: ADBDevice) async {
        do {
            let message = try await adbClient.enableWirelessOverUSB(serial: device.serial)
            showBanner(message)
            await refreshDevices()
        } catch {
            showBanner(error.localizedDescription)
        }
    }

    // MARK: - Navigation

    func loadDirectory(_ path: String, recordHistory: Bool = true) async {
        guard let device = selectedDevice, device.state.isReady else { return }

        let target = ADBParser.normalizePath(path)
        directoryLoadTask?.cancel()
        thumbnailService.cancelPendingThumbnails()

        if recordHistory && target != ADBParser.normalizePath(currentPath) {
            backHistory.append(currentPath)
            forwardHistory.removeAll()
        }

        currentPath = target
        selectedItemIDs.removeAll()
        isLoadingDirectory = true
        directoryError = nil

        let serial = device.serial
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await adbClient.listDirectory(serial: serial, path: target)
                if Task.isCancelled { return }
                self.rawItems = items
                self.isLoadingDirectory = false
            } catch is CancellationError {
                // Ignore superseded navigation
            } catch ADBError.cancelled {
                // Ignore superseded navigation
            } catch {
                if Task.isCancelled { return }
                self.directoryError = error.localizedDescription
                self.rawItems = []
                self.isLoadingDirectory = false
            }
        }
        directoryLoadTask = task
        await task.value
    }

    func refreshCurrentDirectory() async {
        await loadDirectory(currentPath, recordHistory: false)
    }

    func goBack() {
        guard let previous = backHistory.popLast() else { return }
        forwardHistory.append(currentPath)
        Task { await loadDirectory(previous, recordHistory: false) }
    }

    func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(currentPath)
        Task { await loadDirectory(next, recordHistory: false) }
    }

    func goUp() {
        guard canGoUp else { return }
        let parent = ADBParser.parentPath(of: currentPath)
        Task { await loadDirectory(parent, recordHistory: true) }
    }

    func openItem(_ item: AndroidFileItem) {
        guard let device = selectedDevice, device.state.isReady else { return }
        if item.isDirectory {
            Task { await loadDirectory(item.path, recordHistory: true) }
            return
        }
        if item.isSymlink {
            Task {
                if await adbClient.isDirectory(serial: device.serial, path: item.path) {
                    await loadDirectory(item.path, recordHistory: true)
                } else {
                    openInAppPreview(item)
                }
            }
            return
        }
        openInAppPreview(item)
    }

    func openInAppPreview(_ item: AndroidFileItem) {
        guard !item.isDirectory else { return }
        previewingItem = item
    }

    func toggleQuickPreview() {
        if previewingItem != nil {
            previewingItem = nil
            return
        }
        guard selectedItems.count == 1, let item = selectedItems.first, !item.isDirectory else {
            return
        }
        openInAppPreview(item)
    }

    func stepPreview(by delta: Int) {
        guard let current = previewingItem else { return }
        let navigable = displayedItems.filter { !$0.isDirectory }
        guard let idx = navigable.firstIndex(where: { $0.id == current.id }) else { return }
        let nextIndex = idx + delta
        guard navigable.indices.contains(nextIndex) else { return }
        let nextItem = navigable[nextIndex]
        previewingItem = nextItem
        selectedItemIDs = [nextItem.id]
    }

    var isBlockingModalPresented: Bool {
        isWirelessSheetPresented
        || isTransfersSheetVisible
        || isNewFolderAlertPresented
        || itemBeingRenamed != nil
        || isDeleteConfirmPresented
        || isDisconnectConfirmPresented
    }

    func previewItemOnMac(_ item: AndroidFileItem) async {
        guard let device = selectedDevice, device.state.isReady else { return }
        let stagingDir = clipboardManager.createFreshStagingFolder()
        showBanner("Opening \(item.name)...")
        do {
            let urls = try await transferManager.pullItemsAndWait(
                items: [item],
                toLocalDirectory: stagingDir,
                serial: device.serial
            )
            if let fileURL = urls.first {
                NSWorkspace.shared.open(fileURL)
                showBanner("Opened \(item.name)")
            }
        } catch {
            showBanner("Preview failed: \(error.localizedDescription)")
        }
    }

    // MARK: - File Mutations

    func promptNewFolder() {
        newFolderName = "New Folder"
        isNewFolderAlertPresented = true
    }

    func createNewFolder() async {
        guard let device = selectedDevice, device.state.isReady else { return }
        let cleanName = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.contains("/") else {
            showBanner("Invalid folder name.")
            return
        }
        let targetPath = ADBParser.joiningPath(currentPath, cleanName)
        do {
            try await adbClient.createDirectory(serial: device.serial, path: targetPath)
            await refreshCurrentDirectory()
        } catch {
            showBanner("Create folder failed: \(error.localizedDescription)")
        }
    }

    func promptRename(_ item: AndroidFileItem) {
        itemBeingRenamed = item
        renameInputText = item.name
    }

    func commitRename() async {
        guard let device = selectedDevice, device.state.isReady,
              let item = itemBeingRenamed else { return }
        let cleanName = renameInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        itemBeingRenamed = nil
        guard !cleanName.isEmpty, !cleanName.contains("/"), cleanName != item.name else { return }

        let parent = ADBParser.parentPath(of: item.path)
        let targetPath = ADBParser.joiningPath(parent, cleanName)
        do {
            try await adbClient.renameItem(serial: device.serial, from: item.path, to: targetPath)
            await refreshCurrentDirectory()
        } catch {
            showBanner("Rename failed: \(error.localizedDescription)")
        }
    }

    func promptDeleteSelected() {
        let targets = selectedItems
        guard !targets.isEmpty else { return }
        itemsPendingDeletion = targets
        isDeleteConfirmPresented = true
    }

    func commitDelete() async {
        guard let device = selectedDevice, device.state.isReady else { return }
        let paths = itemsPendingDeletion.map(\.path)
        itemsPendingDeletion = []
        guard !paths.isEmpty else { return }

        do {
            try await adbClient.deleteItems(serial: device.serial, paths: paths)
            selectedItemIDs.removeAll()
            await refreshCurrentDirectory()
        } catch {
            showBanner("Delete failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Copy, Paste, Upload & Download

    /// `⌘C`: Pulls selected Android items into staging cache and puts file URLs on macOS pasteboard (`⌘V` works in Finder).
    func copySelectedToClipboard() {
        guard let device = selectedDevice, device.state.isReady else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }

        let stagingDir = clipboardManager.createFreshStagingFolder()
        let serial = device.serial
        showBanner("Copying \(items.count) item(s) to macOS clipboard...")

        Task {
            do {
                let pulledURLs = try await transferManager.pullItemsAndWait(
                    items: items,
                    toLocalDirectory: stagingDir,
                    serial: serial
                )
                clipboardManager.publishPulledFilesToPasteboard(
                    localURLs: pulledURLs,
                    sourceSerial: serial,
                    sourceRemotePaths: items.map(\.path)
                )
                showBanner("Copied \(pulledURLs.count) item(s). Press ⌘V in Finder or another folder to paste.")
            } catch {
                showBanner("Copy failed: \(error.localizedDescription)")
            }
        }
    }

    /// `⌘V`: Pastes either Finder-copied macOS files onto Android (`adb push`) or internal Android-copied items.
    func pasteFromClipboard() {
        guard let device = selectedDevice, device.state.isReady else { return }
        let targetDir = currentPath

        if let internalCopy = clipboardManager.activeInternalAndroidSelection(),
           internalCopy.serial == device.serial {
            Task {
                do {
                    for srcPath in internalCopy.remotePaths {
                        try await adbClient.copyOnDevice(
                            serial: device.serial,
                            sourcePath: srcPath,
                            destinationDirectory: targetDir
                        )
                    }
                    await refreshCurrentDirectory()
                    showBanner("Pasted \(internalCopy.remotePaths.count) item(s) on device.")
                } catch {
                    showBanner("Paste failed: \(error.localizedDescription)")
                }
            }
            return
        }

        let localURLs = clipboardManager.readLocalFileURLsFromPasteboard()
        guard !localURLs.isEmpty else {
            showBanner("Clipboard has no files to paste. Copy files in Finder (⌘C) first.")
            return
        }

        transferManager.enqueueUploads(localURLs: localURLs, toRemoteDirectory: targetDir, serial: device.serial)
        showBanner("Uploading \(localURLs.count) pasted item(s) to \(targetDir)...")
    }

    func uploadViaOpenPanel() {
        guard let device = selectedDevice, device.state.isReady else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose Files or Folders to Copy to Android"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Copy to Android"

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            transferManager.enqueueUploads(
                localURLs: panel.urls,
                toRemoteDirectory: currentPath,
                serial: device.serial
            )
            showBanner("Queued \(panel.urls.count) item(s) for upload.")
        }
    }

    func downloadSelectedViaSavePanel() {
        guard let device = selectedDevice, device.state.isReady else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder on Mac"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Copy to Mac"

        if panel.runModal() == .OK, let destinationFolder = panel.url {
            transferManager.enqueueDownloads(
                items: items,
                toLocalDirectory: destinationFolder,
                serial: device.serial
            )
            showBanner("Downloading \(items.count) item(s) to \(destinationFolder.lastPathComponent)...")
        }
    }

    func handleDroppedFileURLs(_ urls: [URL]) {
        guard let device = selectedDevice, device.state.isReady, !urls.isEmpty else { return }
        transferManager.enqueueUploads(localURLs: urls, toRemoteDirectory: currentPath, serial: device.serial)
        showBanner("Uploading \(urls.count) dropped item(s)...")
    }

    func clearMacClipboard() {
        clipboardManager.clearMacClipboard()
        showBanner("Cleared Mac clipboard.")
    }

    func copySelectedPathsText() {
        let paths = selectedItems.map(\.path).joined(separator: "\n")
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths, forType: .string)
        showBanner("Copied remote path to clipboard.")
    }

    func setSort(field: FileSortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = field.defaultAscending
        }
    }

    var tableSortOrder: [KeyPathComparator<AndroidFileItem>] {
        get {
            let order: SortOrder = sortAscending ? .forward : .reverse
            switch sortField {
            case .name:
                return [KeyPathComparator(\AndroidFileItem.name, order: order)]
            case .modified:
                return [KeyPathComparator(\AndroidFileItem.sortableModifiedDate, order: order)]
            case .size:
                return [KeyPathComparator(\AndroidFileItem.sortableSize, order: order)]
            case .kind:
                return [KeyPathComparator(\AndroidFileItem.kindDescription, order: order)]
            case .fileExtension:
                return [KeyPathComparator(\AndroidFileItem.fileExtension, order: order)]
            }
        }
        set {
            guard let first = newValue.first else { return }
            let ascending = (first.order == .forward)
            switch first.keyPath {
            case \AndroidFileItem.name:
                sortField = .name
            case \AndroidFileItem.sortableModifiedDate:
                sortField = .modified
            case \AndroidFileItem.sortableSize:
                sortField = .size
            case \AndroidFileItem.kindDescription:
                sortField = .kind
            case \AndroidFileItem.fileExtension:
                sortField = .fileExtension
            default:
                return
            }
            sortAscending = ascending
        }
    }

    func selectAllDisplayed() {
        selectedItemIDs = Set(displayedItems.map(\.id))
    }

    func showBanner(_ message: String) {
        statusBanner = message
        Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if self.statusBanner == message {
                self.statusBanner = nil
            }
        }
    }
}
