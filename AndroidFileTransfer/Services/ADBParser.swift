import Foundation

/// Pure parsing and escaping utilities for ADB CLI outputs and remote Android paths.
enum ADBParser {
    // MARK: - Path & Shell Helpers

    static func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func normalizePath(_ path: String) -> String {
        var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "/sdcard" }
        if !cleaned.hasPrefix("/") {
            cleaned = "/" + cleaned
        }
        while cleaned.count > 1 && cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        // Collapse duplicate slashes
        while cleaned.contains("//") {
            cleaned = cleaned.replacingOccurrences(of: "//", with: "/")
        }
        return cleaned
    }

    static func joiningPath(_ base: String, _ component: String) -> String {
        let normalizedBase = normalizePath(base)
        let cleanComponent = component.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanComponent.isEmpty { return normalizedBase }
        if normalizedBase == "/" {
            return "/\(cleanComponent)"
        }
        return "\(normalizedBase)/\(cleanComponent)"
    }

    static func parentPath(of path: String) -> String {
        let normalized = normalizePath(path)
        if normalized == "/" { return "/" }
        let ns = normalized as NSString
        let parent = ns.deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    // MARK: - Progress Parsing

    /// Extracts progress percentage (0.0...1.0) from lines like `[ 42%] /sdcard/video.mp4`.
    static func parseProgressPercentage(from line: String) -> Double? {
        guard let openIdx = line.firstIndex(of: "["),
              let pctIdx = line[openIdx...].firstIndex(of: "%") else {
            return nil
        }
        let numberSlice = line[line.index(after: openIdx)..<pctIdx]
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(numberSlice) else { return nil }
        return min(max(value / 100.0, 0.0), 1.0)
    }

    // MARK: - Devices Parsing

    static func parseDevices(_ output: String) -> [ADBDevice] {
        var devices: [ADBDevice] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("List of devices") || line.hasPrefix("*") {
                continue
            }

            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2 else { continue }

            let serial = tokens[0]
            var stateRaw = tokens[1]
            var metadataStartIndex = 2

            // Handle multi-word "no permissions" state
            if stateRaw == "no", tokens.count >= 3, tokens[2].hasPrefix("permissions") {
                stateRaw = "no"
                metadataStartIndex = 3
            }

            var product: String?
            var model: String?
            var deviceCodeName: String?
            var transportID: String?

            if metadataStartIndex < tokens.count {
                for token in tokens[metadataStartIndex...] {
                    let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    switch parts[0] {
                    case "product": product = parts[1]
                    case "model": model = parts[1]
                    case "device": deviceCodeName = parts[1]
                    case "transport_id": transportID = parts[1]
                    default: break
                    }
                }
            }

            let device = ADBDevice(
                serial: serial,
                state: ADBDevice.DeviceState(rawValue: stateRaw),
                product: product,
                model: model,
                deviceCodeName: deviceCodeName,
                transportID: transportID,
                connectionType: ADBDevice.detectConnectionType(serial: serial)
            )
            devices.append(device)
        }

        return devices
    }

    // MARK: - mDNS Services Parsing

    static func parseMDNSServices(_ output: String) -> [MDNSService] {
        var services: [MDNSService] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("List of discovered") || line.hasPrefix("*") {
                continue
            }

            let columns = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard columns.count >= 3 else { continue }

            let instanceName = columns[0]
            let serviceType = columns[1]
            let endpoint = columns[2]

            guard let lastColon = endpoint.lastIndex(of: ":"),
                  let port = Int(endpoint[endpoint.index(after: lastColon)...]) else {
                continue
            }
            let ipAddress = String(endpoint[..<lastColon])
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

            services.append(MDNSService(
                instanceName: instanceName,
                serviceType: serviceType,
                ipAddress: ipAddress,
                port: port
            ))
        }

        return services
    }

    // MARK: - Directory Listing Parsing

    private static let isoDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let isoFullTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let shortMonthTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d HH:mm yyyy"
        return formatter
    }()

    private static let shortMonthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d yyyy"
        return formatter
    }()

    /// Parses `ls -la` output from Android toybox/toolbox/mksh into `AndroidFileItem` values.
    static func parseDirectoryListing(_ output: String, parentPath: String) -> [AndroidFileItem] {
        let normalizedParent = normalizePath(parentPath)
        var items: [AndroidFileItem] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.replacingOccurrences(of: "\r", with: "")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("total ") { continue }
            if trimmed.hasPrefix("ls:") { continue }

            guard let item = parseListingLine(line, parentPath: normalizedParent) else {
                continue
            }
            if item.name == "." || item.name == ".." {
                continue
            }
            items.append(item)
        }

        return items
    }

    private static func parseListingLine(_ line: String, parentPath: String) -> AndroidFileItem? {
        // Match standard `ls -la` line while preserving exact spacing in filename:
        // perms links owner group size date time_or_year name
        // Examples:
        // drwxrwx--x 5 root sdcard_rw 4096 2026-12-05 14:22 My Folder
        // -rw-rw---- 1 u0_a123 media_rw 1048576 2026-12-05 14:22:30.123456789 +0530 file.jpg
        // lrwxrwxrwx 1 root root 21 2026-01-01 00:00 sdcard -> /storage/self/primary
        // -rw-r--r-- 1 root root 1024 Dec  5 14:22 notes.txt
        guard let firstChar = line.first,
              ["-", "d", "l", "c", "b", "p", "s"].contains(firstChar) else {
            return nil
        }
        // Skip block/character special files
        if firstChar == "c" || firstChar == "b" {
            return nil
        }

        let nsLine = line as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)

        // Pattern 1: ISO date (YYYY-MM-DD HH:MM[:SS[.ns]] [±HHMM])
        let isoRegex = try! NSRegularExpression(
            pattern: #"^([\-dlps][rwxstST\-]{9}[.+@]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?)(?:\s+[+-]\d{4})?\s+(.+)$"#
        )

        var permissions: String?
        var size: Int64 = 0
        var date: Date?
        var rawName: String?

        if let match = isoRegex.firstMatch(in: line, range: fullRange) {
            permissions = nsLine.substring(with: match.range(at: 1))
            size = Int64(nsLine.substring(with: match.range(at: 2))) ?? 0
            let datePart = nsLine.substring(with: match.range(at: 3))
            let timePart = nsLine.substring(with: match.range(at: 4))
            let cleanTime = String(timePart.split(separator: ".").first ?? Substring(timePart))
            if cleanTime.count == 8 {
                date = isoFullTimeFormatter.date(from: "\(datePart) \(cleanTime)")
            } else {
                date = isoDateTimeFormatter.date(from: "\(datePart) \(cleanTime)")
            }
            rawName = nsLine.substring(with: match.range(at: 5))
        } else {
            // Pattern 2: Classic Unix `MMM d HH:mm` or `MMM d yyyy`
            let unixRegex = try! NSRegularExpression(
                pattern: #"^([\-dlps][rwxstST\-]{9}[.+@]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s+(.+)$"#
            )
            if let match = unixRegex.firstMatch(in: line, range: fullRange) {
                permissions = nsLine.substring(with: match.range(at: 1))
                size = Int64(nsLine.substring(with: match.range(at: 2))) ?? 0
                let month = nsLine.substring(with: match.range(at: 3))
                let day = nsLine.substring(with: match.range(at: 4))
                let timeOrYear = nsLine.substring(with: match.range(at: 5))
                if timeOrYear.contains(":") {
                    let currentYear = Calendar.current.component(.year, from: Date())
                    date = shortMonthTimeFormatter.date(from: "\(month) \(day) \(timeOrYear) \(currentYear)")
                } else {
                    date = shortMonthYearFormatter.date(from: "\(month) \(day) \(timeOrYear)")
                }
                rawName = nsLine.substring(with: match.range(at: 6))
            }
        }

        guard let perms = permissions, let rawNameField = rawName else {
            return nil
        }

        let isDirectory = perms.hasPrefix("d")
        let isSymlink = perms.hasPrefix("l")

        var name = rawNameField
        var symlinkTarget: String?
        if isSymlink, let arrowRange = rawNameField.range(of: " -> ") {
            name = String(rawNameField[..<arrowRange.lowerBound])
            symlinkTarget = String(rawNameField[arrowRange.upperBound...])
        }

        // Remove surrounding quotes if some ls implementations quote special names
        if name.count >= 2 && ((name.hasPrefix("'") && name.hasSuffix("'")) || (name.hasPrefix("\"") && name.hasSuffix("\""))) {
            name = String(name.dropFirst().dropLast())
        }

        guard !name.isEmpty else { return nil }

        let itemPath = joiningPath(parentPath, name)
        return AndroidFileItem(
            name: name,
            path: itemPath,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            symlinkTarget: symlinkTarget,
            size: size,
            modifiedDate: date,
            permissions: perms
        )
    }
}
