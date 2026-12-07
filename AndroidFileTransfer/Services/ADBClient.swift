import Foundation

/// High-level ADB client for device management, wireless pairing, filesystem browsing, and file transfers.
final class ADBClient: Sendable {
    private let runner = ADBCommandRunner()

    func resolveADBPath() async -> String? {
        await runner.resolveADBPath()
    }

    func restartServer() async throws {
        _ = try await runner.run(arguments: ["kill-server"])
        let startResult = try await runner.run(arguments: ["start-server"])
        if startResult.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: startResult.exitCode, message: startResult.combinedOutput)
        }
    }

    // MARK: - Device Discovery & Wireless ADB

    func listDevices() async throws -> [ADBDevice] {
        let result = try await runner.run(arguments: ["devices", "-l"])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
        return ADBParser.parseDevices(result.stdout)
    }

    func listMDNSServices() async throws -> [MDNSService] {
        let result = try await runner.run(arguments: ["mdns", "services"])
        if result.exitCode != 0 {
            return []
        }
        return ADBParser.parseMDNSServices(result.stdout)
    }

    func pairWirelessDevice(endpoint: String, pairingCode: String) async throws -> String {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCode = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await runner.run(arguments: ["pair", cleanEndpoint, cleanCode])
        let output = result.combinedOutput
        if result.exitCode != 0 || output.lowercased().contains("failed") || output.lowercased().contains("error") {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: output)
        }
        return output
    }

    func connectWirelessDevice(endpoint: String) async throws -> String {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await runner.run(arguments: ["connect", cleanEndpoint])
        let output = result.combinedOutput
        if result.exitCode != 0 || output.lowercased().contains("failed") || output.lowercased().contains("unable to connect") {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: output)
        }
        return output
    }

    func disconnectDevice(serial: String) async throws -> String {
        let result = try await runner.run(arguments: ["disconnect", serial])
        let output = result.combinedOutput
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: output)
        }
        return output
    }

    /// Flushes buffered filesystem writes on the Android device prior to disconnecting.
    func flushDeviceStorage(serial: String) async {
        _ = try? await runner.run(arguments: ["-s", serial, "shell", "sync"])
    }

    /// Switches a wired USB device to TCP/IP mode on port 5555, resolves its Wi-Fi IP, and connects wirelessly.
    func enableWirelessOverUSB(serial: String, port: Int = 5555) async throws -> String {
        let ipResult = try await runner.run(arguments: ["-s", serial, "shell", "ip route"])
        guard let wifiIP = Self.extractWiFiIP(from: ipResult.stdout) else {
            throw ADBError.commandFailed(
                exitCode: 1,
                message: "Could not determine device Wi-Fi IP address. Make sure the phone is connected to Wi-Fi."
            )
        }

        let tcpipResult = try await runner.run(arguments: ["-s", serial, "tcpip", "\(port)"])
        if tcpipResult.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: tcpipResult.exitCode, message: tcpipResult.combinedOutput)
        }

        // Wait briefly for adbd on device to restart in TCP mode
        try await Task.sleep(nanoseconds: 1_200_000_000)
        return try await connectWirelessDevice(endpoint: "\(wifiIP):\(port)")
    }

    private static func extractWiFiIP(from ipRouteOutput: String) -> String? {
        for line in ipRouteOutput.components(separatedBy: .newlines) {
            guard line.contains("wlan") || line.contains("src ") else { continue }
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if let srcIndex = tokens.firstIndex(of: "src"), srcIndex + 1 < tokens.count {
                let candidate = tokens[srcIndex + 1]
                if candidate.split(separator: ".").count == 4 {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - Filesystem Browsing & Operations

    func listDirectory(serial: String, path: String) async throws -> [AndroidFileItem] {
        let normalized = ADBParser.normalizePath(path)
        // Trailing slash ensures symlinks like `/sdcard` list their target directory's contents.
        let targetForLS = normalized == "/" ? "/" : "\(normalized)/"
        let escaped = ADBParser.shellEscape(targetForLS)
        let result = try await runner.run(arguments: ["-s", serial, "shell", "ls -la \(escaped)"])

        if result.exitCode != 0 {
            let msg = result.combinedOutput
            throw ADBError.commandFailed(
                exitCode: result.exitCode,
                message: msg.isEmpty ? "Cannot list \(normalized)" : msg
            )
        }

        return ADBParser.parseDirectoryListing(result.stdout, parentPath: normalized)
    }

    func isDirectory(serial: String, path: String) async -> Bool {
        let escaped = ADBParser.shellEscape(ADBParser.normalizePath(path))
        let result = try? await runner.run(arguments: ["-s", serial, "shell", "test -d \(escaped) && echo DIR"])
        return result?.stdout.contains("DIR") == true
    }

    func remoteFileSize(serial: String, path: String) async -> Int64? {
        let escaped = ADBParser.shellEscape(ADBParser.normalizePath(path))
        guard let result = try? await runner.run(arguments: ["-s", serial, "shell", "stat -c %s \(escaped) 2>/dev/null"]),
              result.exitCode == 0 else {
            return nil
        }
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int64(trimmed)
    }

    func createDirectory(serial: String, path: String) async throws {
        let escaped = ADBParser.shellEscape(ADBParser.normalizePath(path))
        let result = try await runner.run(arguments: ["-s", serial, "shell", "mkdir -p \(escaped)"])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }

    func renameItem(serial: String, from sourcePath: String, to destinationPath: String) async throws {
        let escapedSrc = ADBParser.shellEscape(ADBParser.normalizePath(sourcePath))
        let escapedDst = ADBParser.shellEscape(ADBParser.normalizePath(destinationPath))
        let result = try await runner.run(arguments: ["-s", serial, "shell", "mv \(escapedSrc) \(escapedDst)"])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }

    func deleteItems(serial: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let escapedList = paths.map { ADBParser.shellEscape(ADBParser.normalizePath($0)) }.joined(separator: " ")
        let result = try await runner.run(arguments: ["-s", serial, "shell", "rm -rf \(escapedList)"])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }

    func copyOnDevice(serial: String, sourcePath: String, destinationDirectory: String) async throws {
        let src = ADBParser.normalizePath(sourcePath)
        let dstDir = ADBParser.normalizePath(destinationDirectory)
        let srcName = (src as NSString).lastPathComponent
        var candidateDst = ADBParser.joiningPath(dstDir, srcName)

        // Avoid overwriting if pasting into the same folder
        if src == candidateDst {
            let ext = (srcName as NSString).pathExtension
            let base = (srcName as NSString).deletingPathExtension
            let copyName = ext.isEmpty ? "\(base) copy" : "\(base) copy.\(ext)"
            candidateDst = ADBParser.joiningPath(dstDir, copyName)
        }

        let result = try await runner.run(arguments: [
            "-s", serial, "shell",
            "cp -r \(ADBParser.shellEscape(src)) \(ADBParser.shellEscape(candidateDst))"
        ])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }

    // MARK: - Streaming Read (Thumbnails & In-App Preview)

    /// Streams raw file bytes directly from the device via `adb exec-out` without creating user downloads.
    func readFileData(serial: String, remotePath: String, maxBytes: Int? = nil) async throws -> ADBDataResult {
        let escaped = ADBParser.shellEscape(ADBParser.normalizePath(remotePath))
        let result = try await runner.runData(
            arguments: ["-s", serial, "exec-out", "cat \(escaped)"],
            maxBytes: maxBytes
        )
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.stderr)
        }
        return result
    }

    // MARK: - Transfers

    func push(
        serial: String,
        localURL: URL,
        remoteDirectory: String,
        onProgress: @escaping @Sendable (Double?, String) -> Void
    ) async throws {
        let targetDir = ADBParser.normalizePath(remoteDirectory)
        let remoteTarget = ADBParser.joiningPath(targetDir, localURL.lastPathComponent)
        let result = try await runner.runWithProgress(
            arguments: ["-s", serial, "push", localURL.path, remoteTarget],
            onProgress: onProgress
        )
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }

    func pull(
        serial: String,
        remotePath: String,
        localDestinationURL: URL,
        onProgress: @escaping @Sendable (Double?, String) -> Void
    ) async throws {
        let normalizedRemote = ADBParser.normalizePath(remotePath)
        let result = try await runner.runWithProgress(
            arguments: ["-s", serial, "pull", "-a", normalizedRemote, localDestinationURL.path],
            onProgress: onProgress
        )
        if result.exitCode != 0 {
            throw ADBError.commandFailed(exitCode: result.exitCode, message: result.combinedOutput)
        }
    }
}
