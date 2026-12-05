import Foundation

/// Represents a Wireless Debugging mDNS service advertised by `adb mdns services`.
struct MDNSService: Identifiable, Hashable, Sendable {
    let instanceName: String
    let serviceType: String
    let ipAddress: String
    let port: Int

    var id: String { "\(instanceName)-\(serviceType)-\(ipAddress):\(port)" }

    var endpoint: String { "\(ipAddress):\(port)" }

    var isPairingService: Bool {
        serviceType.contains("pairing")
    }

    var isConnectService: Bool {
        serviceType.contains("connect") || serviceType == "_adb._tcp"
    }
}
