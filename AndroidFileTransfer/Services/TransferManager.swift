import Foundation
import Observation

/// Manages queued, active, and finished file transfers with live progress updates.
@MainActor
@Observable
final class TransferManager {
    private let adbClient: ADBClient
    private var runningHandles: [UUID: Task<Void, Never>] = [:]
    private let maxConcurrentTransfers = 2

    var tasks: [TransferTask] = []
    var onDirectoryMutated: ((_ serial: String, _ directoryPath: String) -> Void)?

    init(adbClient: ADBClient) {
        self.adbClient = adbClient
    }

    var activeCount: Int {
        tasks.filter { $0.status.isActive }.count
    }

    var hasFinishedTasks: Bool {
        tasks.contains { $0.status.isFinished }
    }

    func activeTasks(for serial: String) -> [TransferTask] {
        tasks.filter { $0.deviceSerial == serial && $0.status.isActive }
    }

    func cancelTasks(for serial: String) {
        let ids = activeTasks(for: serial).map(\.id)
        for id in ids {
            cancelTask(id: id)
        }
    }

    func enqueueUploads(localURLs: [URL], toRemoteDirectory remoteDirectory: String, serial: String) {
        let normalizedDir = ADBParser.normalizePath(remoteDirectory)
        for url in localURLs {
            let destination = ADBParser.joiningPath(normalizedDir, url.lastPathComponent)
            let localSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
            let task = TransferTask(
                itemName: url.lastPathComponent,
                direction: .toAndroid,
                deviceSerial: serial,
                sourcePath: url.path,
                destinationPath: destination,
                expectedBytes: localSize
            )
            tasks.insert(task, at: 0)
        }
        pumpQueue()
    }

    func enqueueDownloads(items: [AndroidFileItem], toLocalDirectory localDirectory: URL, serial: String) {
        for item in items {
            let localTarget = Self.uniqueLocalURL(in: localDirectory, preferredName: item.name)
            let task = TransferTask(
                itemName: item.name,
                direction: .toMac,
                deviceSerial: serial,
                sourcePath: item.path,
                destinationPath: localTarget.path,
                expectedBytes: item.isDirectory ? nil : item.size
            )
            tasks.insert(task, at: 0)
        }
        pumpQueue()
    }

    /// Pulls items into a staging folder immediately and awaits completion (used for `⌘C` clipboard copy, Quick Look, and Drag-Out).
    func pullItemsAndWait(
        items: [AndroidFileItem],
        toLocalDirectory localDirectory: URL,
        serial: String
    ) async throws -> [URL] {
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        var pulledURLs: [URL] = []

        for item in items {
            let localTarget = Self.uniqueLocalURL(in: localDirectory, preferredName: item.name)
            let taskID = UUID()
            let expected = item.isDirectory ? nil : item.size
            let task = TransferTask(
                id: taskID,
                itemName: item.name,
                direction: .toMac,
                deviceSerial: serial,
                sourcePath: item.path,
                destinationPath: localTarget.path,
                expectedBytes: expected,
                detailText: "Starting...",
                status: .running
            )
            tasks.insert(task, at: 0)

            let monitorTask = startLocalPullMonitor(taskID: taskID, localURL: localTarget, expectedBytes: expected)
            let pullTask = Task {
                try await adbClient.pull(
                    serial: serial,
                    remotePath: item.path,
                    localDestinationURL: localTarget
                ) { [weak self] pct, line in
                    Task { @MainActor in
                        self?.updateTaskProgress(id: taskID, progress: pct, detail: line)
                    }
                }
            }
            runningHandles[taskID] = Task {
                await withTaskCancellationHandler {
                    _ = try? await pullTask.value
                } onCancel: {
                    pullTask.cancel()
                }
            }

            do {
                try await withTaskCancellationHandler {
                    try await pullTask.value
                } onCancel: {
                    pullTask.cancel()
                }
                monitorTask?.cancel()
                runningHandles[taskID] = nil
                markCompleted(id: taskID)
                pulledURLs.append(localTarget)
            } catch is CancellationError {
                monitorTask?.cancel()
                runningHandles[taskID] = nil
                markCancelled(id: taskID)
                throw CancellationError()
            } catch ADBError.cancelled {
                monitorTask?.cancel()
                runningHandles[taskID] = nil
                markCancelled(id: taskID)
                throw CancellationError()
            } catch {
                monitorTask?.cancel()
                runningHandles[taskID] = nil
                markFailed(id: taskID, message: error.localizedDescription)
                throw error
            }
        }

        return pulledURLs
    }

    func cancelTask(id: UUID) {
        runningHandles[id]?.cancel()
        runningHandles[id] = nil
        if let index = tasks.firstIndex(where: { $0.id == id }),
           tasks[index].direction == .toMac {
            try? FileManager.default.removeItem(atPath: tasks[index].destinationPath)
        }
        markCancelled(id: id)
        pumpQueue()
    }

    func clearFinished() {
        tasks.removeAll { $0.status.isFinished }
    }

    private func pumpQueue() {
        let currentRunning = tasks.filter { $0.status == .running }.count
        guard currentRunning < maxConcurrentTransfers else { return }

        let availableSlots = maxConcurrentTransfers - currentRunning
        let queued = tasks.filter { $0.status == .queued }.suffix(availableSlots)

        for task in queued {
            startTask(id: task.id)
        }
    }

    private func startTask(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let snapshot = tasks[index]
        tasks[index].status = .running
        tasks[index].detailText = "Starting..."

        let handle = Task { [weak self] in
            guard let self else { return }
            do {
                switch snapshot.direction {
                case .toAndroid:
                    let parentRemote = ADBParser.parentPath(of: snapshot.destinationPath)
                    let monitorTask = self.startRemotePushMonitor(
                        taskID: id,
                        serial: snapshot.deviceSerial,
                        remotePath: snapshot.destinationPath,
                        expectedBytes: snapshot.expectedBytes
                    )
                    defer { monitorTask?.cancel() }
                    try await adbClient.push(
                        serial: snapshot.deviceSerial,
                        localURL: URL(fileURLWithPath: snapshot.sourcePath),
                        remoteDirectory: parentRemote
                    ) { [weak self] pct, line in
                        Task { @MainActor in
                            self?.updateTaskProgress(id: id, progress: pct, detail: line)
                        }
                    }
                    self.markCompleted(id: id)
                    self.onDirectoryMutated?(snapshot.deviceSerial, parentRemote)

                case .toMac:
                    let localURL = URL(fileURLWithPath: snapshot.destinationPath)
                    let monitorTask = self.startLocalPullMonitor(
                        taskID: id,
                        localURL: localURL,
                        expectedBytes: snapshot.expectedBytes
                    )
                    defer { monitorTask?.cancel() }
                    try await adbClient.pull(
                        serial: snapshot.deviceSerial,
                        remotePath: snapshot.sourcePath,
                        localDestinationURL: localURL
                    ) { [weak self] pct, line in
                        Task { @MainActor in
                            self?.updateTaskProgress(id: id, progress: pct, detail: line)
                        }
                    }
                    self.markCompleted(id: id)

                case .onDevice:
                    let targetDir = ADBParser.parentPath(of: snapshot.destinationPath)
                    try await adbClient.copyOnDevice(
                        serial: snapshot.deviceSerial,
                        sourcePath: snapshot.sourcePath,
                        destinationDirectory: targetDir
                    )
                    self.markCompleted(id: id)
                    self.onDirectoryMutated?(snapshot.deviceSerial, targetDir)
                }
            } catch is CancellationError {
                self.markCancelled(id: id)
            } catch ADBError.cancelled {
                self.markCancelled(id: id)
            } catch {
                self.markFailed(id: id, message: error.localizedDescription)
            }

            self.runningHandles[id] = nil
            self.pumpQueue()
        }

        runningHandles[id] = handle
    }

    private func startRemotePushMonitor(
        taskID: UUID,
        serial: String,
        remotePath: String,
        expectedBytes: Int64?
    ) -> Task<Void, Never>? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 750_000_000)
                if Task.isCancelled { break }
                guard let self else { break }
                if let currentBytes = await self.adbClient.remoteFileSize(serial: serial, path: remotePath) {
                    let ratio = min(max(Double(currentBytes) / Double(expectedBytes), 0.0), 0.99)
                    let currentStr = ByteCountFormatter.string(fromByteCount: currentBytes, countStyle: .file)
                    let totalStr = ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
                    let pctInt = Int((ratio * 100).rounded())
                    await MainActor.run {
                        guard let index = self.tasks.firstIndex(where: { $0.id == taskID }),
                              self.tasks[index].status == .running else { return }
                        if ratio > self.tasks[index].progress {
                            self.tasks[index].progress = ratio
                        }
                        self.tasks[index].detailText = "\(currentStr) of \(totalStr) (\(pctInt)%)"
                    }
                }
            }
        }
    }

    private func startLocalPullMonitor(
        taskID: UUID,
        localURL: URL,
        expectedBytes: Int64?
    ) -> Task<Void, Never>? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { break }
                if let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path),
                   let currentBytes = attrs[.size] as? Int64 {
                    let ratio = min(max(Double(currentBytes) / Double(expectedBytes), 0.0), 0.99)
                    let currentStr = ByteCountFormatter.string(fromByteCount: currentBytes, countStyle: .file)
                    let totalStr = ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
                    let pctInt = Int((ratio * 100).rounded())
                    await MainActor.run {
                        guard let self,
                              let index = self.tasks.firstIndex(where: { $0.id == taskID }),
                              self.tasks[index].status == .running else { return }
                        if ratio > self.tasks[index].progress {
                            self.tasks[index].progress = ratio
                        }
                        self.tasks[index].detailText = "\(currentStr) of \(totalStr) (\(pctInt)%)"
                    }
                }
            }
        }
    }

    private func updateTaskProgress(id: UUID, progress: Double?, detail: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].status == .running else { return }
        if let progress, progress >= tasks[index].progress {
            tasks[index].progress = progress
        }
        if !detail.isEmpty {
            tasks[index].detailText = detail
        }
    }

    private func markCompleted(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].status != .cancelled else { return }
        tasks[index].progress = 1.0
        tasks[index].status = .completed
        tasks[index].detailText = "Completed"
    }

    private func markFailed(id: UUID, message: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].status != .cancelled else { return }
        tasks[index].status = .failed(message)
        tasks[index].detailText = message
    }

    private func markCancelled(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].status = .cancelled
        tasks[index].detailText = "Cancelled"
    }

    static func uniqueLocalURL(in directory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let ext = (preferredName as NSString).pathExtension
        let base = (preferredName as NSString).deletingPathExtension
        var counter = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            let next = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: next.path) {
                return next
            }
            counter += 1
        }
    }
}
