import Foundation

/// Represents an Android device reported by `adb devices -l`.
struct ADBDevice: Identifiable, Hashable, Sendable {
    enum ConnectionType: String, Sendable {
        case wired
        case wireless

        var label: String {
            switch self {
            case .wired: return "USB"
            case .wireless: return "Wi-Fi"
            }
        }

        var symbolName: String {
            switch self {
            case .wired: return "cable.connector"
            case .wireless: return "wifi"
            }
        }
    }

    enum DeviceState: Hashable, Sendable {
        case device
        case unauthorized
        case offline
        case authorizing
        case noPermissions
        case unknown(String)

        init(rawValue: String) {
            switch rawValue.lowercased() {
            case "device": self = .device
            case "unauthorized": self = .unauthorized
            case "offline": self = .offline
            case "authorizing": self = .authorizing
            case "no": self = .noPermissions
            default: self = .unknown(rawValue)
            }
        }

        var isReady: Bool {
            self == .device
        }

        var label: String {
            switch self {
            case .device: return "Connected"
            case .unauthorized: return "Unauthorized"
            case .offline: return "Offline"
            case .authorizing: return "Authorizing"
            case .noPermissions: return "No Permissions"
            case .unknown(let value): return value.capitalized
            }
        }
    }

    let serial: String
    let state: DeviceState
    let product: String?
    let model: String?
    let deviceCodeName: String?
    let transportID: String?
    let connectionType: ConnectionType

    var id: String { serial }

    var displayName: String {
        if let model, !model.isEmpty {
            return model.replacingOccurrences(of: "_", with: " ")
        }
        if let product, !product.isEmpty {
            return product.replacingOccurrences(of: "_", with: " ")
        }
        if let deviceCodeName, !deviceCodeName.isEmpty {
            return deviceCodeName
        }
        return serial
    }

    var subtitle: String {
        if connectionType == .wireless {
            return "Wireless (\(serial))"
        }
        return "Wired (\(serial))"
    }

    static func detectConnectionType(serial: String) -> ConnectionType {
        if serial.contains("._adb-tls-connect._tcp") || serial.contains("._adb._tcp") {
            return .wireless
        }
        // IPv4:port or [IPv6]:port
        if serial.contains(":") {
            return .wireless
        }
        return .wired
    }
}
