import Foundation
import Darwin

enum ADBError: LocalizedError, Sendable {
    case adbNotFound
    case commandFailed(exitCode: Int32, message: String)
    case deviceNotReady(String)
    case invalidOutput(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .adbNotFound:
            return "ADB binary not found. Install Android Platform Tools (e.g. `brew install android-platform-tools`) or select the `adb` path in Settings."
        case .commandFailed(_, let message):
            return message.isEmpty ? "ADB command failed." : message
        case .deviceNotReady(let state):
            return "Device is not ready (\(state))."
        case .invalidOutput(let detail):
            return "Unexpected ADB output: \(detail)"
        case .cancelled:
            return "Operation cancelled."
        }
    }
}

struct ADBCommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

struct ADBDataResult: Sendable {
    let exitCode: Int32
    let data: Data
    let stderr: String
    let wasTruncated: Bool
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

private final class PipeCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var truncated = false

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func appendStdout(_ chunk: Data) {
        lock.lock()
        stdoutData.append(chunk)
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    func markTruncated() {
        lock.lock()
        truncated = true
        lock.unlock()
    }

    func snapshot() -> (stdout: String, stderr: String) {
        lock.lock()
        let out = String(data: stdoutData, encoding: .utf8) ?? ""
        let err = String(data: stderrData, encoding: .utf8) ?? ""
        lock.unlock()
        return (out, err)
    }

    func dataSnapshot() -> (data: Data, stderr: String, wasTruncated: Bool) {
        lock.lock()
        let data = stdoutData
        let err = String(data: stderrData, encoding: .utf8) ?? ""
        let wasTruncated = truncated
        lock.unlock()
        return (data, err, wasTruncated)
    }
}

private final class PTYCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var collectedOutput = ""
    private var lineBuffer = ""

    func appendChunk(_ chunk: String) -> [String] {
        lock.lock()
        collectedOutput.append(chunk)
        lineBuffer.append(chunk)
        let parts = lineBuffer.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        lineBuffer = parts.last ?? ""
        var completed = Array(parts.dropLast())
        // Also emit current line buffer immediately if it already contains a complete `[ xx%]` token
        let pending = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty && ADBParser.parseProgressPercentage(from: pending) != nil {
            completed.append(pending)
        }
        lock.unlock()
        return completed
    }

    func finalize(tail: String?) -> String {
        lock.lock()
        if let tail, !tail.isEmpty {
            collectedOutput.append(tail)
        }
        let snapshot = collectedOutput
        lock.unlock()
        return snapshot
    }
}

/// Executes `adb` commands asynchronously without blocking the main actor.
actor ADBCommandRunner {
    private static let customPathDefaultsKey = "customADBPath"

    static var defaultSearchPaths: [String] {
        var paths: [String] = []
        if let bundled = Bundle.main.path(forResource: "adb", ofType: nil) {
            paths.append(bundled)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        paths.append(contentsOf: [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/usr/bin/adb"
        ])
        return paths
    }

    func resolveADBPath() -> String? {
        if let custom = UserDefaults.standard.string(forKey: Self.customPathDefaultsKey),
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           FileManager.default.isExecutableFile(atPath: custom) {
            return custom
        }
        for path in Self.defaultSearchPaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    func run(arguments: [String]) async throws -> ADBCommandResult {
        guard let adbPath = resolveADBPath() else {
            throw ADBError.adbNotFound
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        if env["HOME"] == nil {
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let cancelFlag = CancellationFlag()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stdoutQueue = DispatchQueue(label: "com.androidfiletransfer.adb.stdout")
                let stderrQueue = DispatchQueue(label: "com.androidfiletransfer.adb.stderr")
                let capture = PipeCaptureState()
                let group = DispatchGroup()

                group.enter()
                stdoutQueue.async {
                    capture.setStdout(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                group.enter()
                stderrQueue.async {
                    capture.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                process.terminationHandler = { terminated in
                    group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        if cancelFlag.isCancelled {
                            continuation.resume(throwing: ADBError.cancelled)
                            return
                        }
                        let output = capture.snapshot()
                        let result = ADBCommandResult(
                            exitCode: terminated.terminationStatus,
                            stdout: output.stdout,
                            stderr: output.stderr
                        )
                        continuation.resume(returning: result)
                    }
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            if process.isRunning {
                process.terminate()
            }
        }
    }

    /// Runs an ADB command and captures raw stdout `Data` (binary-safe, e.g. for `exec-out`).
    func runData(arguments: [String], maxBytes: Int? = nil) async throws -> ADBDataResult {
        guard let adbPath = resolveADBPath() else {
            throw ADBError.adbNotFound
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        if env["HOME"] == nil {
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let cancelFlag = CancellationFlag()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stdoutQueue = DispatchQueue(label: "com.androidfiletransfer.adb.data.stdout")
                let stderrQueue = DispatchQueue(label: "com.androidfiletransfer.adb.data.stderr")
                let capture = PipeCaptureState()
                let group = DispatchGroup()

                group.enter()
                stdoutQueue.async {
                    let handle = stdoutPipe.fileHandleForReading
                    if let maxBytes {
                        var total = 0
                        while total < maxBytes {
                            let toRead = min(65_536, maxBytes - total)
                            guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
                                break
                            }
                            capture.appendStdout(chunk)
                            total += chunk.count
                        }
                        if total >= maxBytes {
                            // Probe 1 more byte to know if stream actually exceeded maxBytes
                            if let extra = try? handle.read(upToCount: 1), !extra.isEmpty {
                                capture.markTruncated()
                            }
                            if process.isRunning {
                                process.terminate()
                            }
                            try? handle.close()
                        }
                    } else {
                        capture.setStdout(handle.readDataToEndOfFile())
                    }
                    group.leave()
                }

                group.enter()
                stderrQueue.async {
                    capture.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                process.terminationHandler = { terminated in
                    group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        if cancelFlag.isCancelled {
                            continuation.resume(throwing: ADBError.cancelled)
                            return
                        }
                        let snapshot = capture.dataSnapshot()
                        let exitCode = snapshot.wasTruncated ? 0 : terminated.terminationStatus
                        continuation.resume(returning: ADBDataResult(
                            exitCode: exitCode,
                            data: snapshot.data,
                            stderr: snapshot.stderr,
                            wasTruncated: snapshot.wasTruncated
                        ))
                    }
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            if process.isRunning {
                process.terminate()
            }
        }
    }

    /// Runs a command attached to a pseudo-TTY so `adb push` / `adb pull` emit live `[ xx%]` progress lines.
    func runWithProgress(
        arguments: [String],
        onProgress: @escaping @Sendable (Double?, String) -> Void
    ) async throws -> ADBCommandResult {
        guard let adbPath = resolveADBPath() else {
            throw ADBError.adbNotFound
        }

        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var winSize = winsize(ws_row: 24, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&masterFD, &slaveFD, nil, nil, &winSize) == 0 else {
            // Fallback to normal piped execution if PTY allocation fails
            return try await run(arguments: arguments)
        }

        let masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
        let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = arguments
        process.standardOutput = slaveHandle
        process.standardError = slaveHandle

        var env = ProcessInfo.processInfo.environment
        if env["HOME"] == nil {
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        process.environment = env
        let cancelFlag = CancellationFlag()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let readQueue = DispatchQueue(label: "com.androidfiletransfer.adb.pty")
                let capture = PTYCaptureState()

                masterHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    guard let chunk = String(data: data, encoding: .utf8) else { return }
                    let completed = capture.appendChunk(chunk)

                    for rawLine in completed {
                        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        let pct = ADBParser.parseProgressPercentage(from: trimmed)
                        onProgress(pct, trimmed)
                    }
                }

                process.terminationHandler = { terminated in
                    try? slaveHandle.close()
                    readQueue.asyncAfter(deadline: .now() + 0.05) {
                        masterHandle.readabilityHandler = nil
                        let remaining = masterHandle.availableData
                        let tail = String(data: remaining, encoding: .utf8)
                        let outputSnapshot = capture.finalize(tail: tail)
                        try? masterHandle.close()

                        if cancelFlag.isCancelled {
                            continuation.resume(throwing: ADBError.cancelled)
                            return
                        }
                        continuation.resume(returning: ADBCommandResult(
                            exitCode: terminated.terminationStatus,
                            stdout: outputSnapshot,
                            stderr: ""
                        ))
                    }
                }

                do {
                    try process.run()
                    // Close parent's copy of slaveFD after spawn so EOF arrives when child exits
                    try? slaveHandle.close()
                } catch {
                    masterHandle.readabilityHandler = nil
                    try? slaveHandle.close()
                    try? masterHandle.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
