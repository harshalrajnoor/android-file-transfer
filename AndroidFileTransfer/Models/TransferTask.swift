import Foundation

/// Represents an active, queued, or completed file transfer between macOS and Android.
struct TransferTask: Identifiable, Hashable, Sendable {
    enum Direction: String, Sendable {
        case toAndroid = "Upload to Android"
        case toMac = "Download to Mac"
        case onDevice = "Copy on Device"

        var symbolName: String {
            switch self {
            case .toAndroid: return "arrow.up.circle.fill"
            case .toMac: return "arrow.down.circle.fill"
            case .onDevice: return "doc.on.doc.fill"
            }
        }
    }

    enum Status: Hashable, Sendable {
        case queued
        case running
        case completed
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self {
            case .queued, .running: return true
            default: return false
            }
        }

        var isFinished: Bool {
            !isActive
        }

        var label: String {
            switch self {
            case .queued: return "Queued"
            case .running: return "Transferring..."
            case .completed: return "Completed"
            case .failed(let message): return "Failed: \(message)"
            case .cancelled: return "Cancelled"
            }
        }
    }

    let id: UUID
    let itemName: String
    let direction: Direction
    let deviceSerial: String
    let sourcePath: String
    let destinationPath: String
    let expectedBytes: Int64?
    var progress: Double
    var detailText: String
    var status: Status
    let createdAt: Date

    init(
        id: UUID = UUID(),
        itemName: String,
        direction: Direction,
        deviceSerial: String,
        sourcePath: String,
        destinationPath: String,
        expectedBytes: Int64? = nil,
        progress: Double = 0,
        detailText: String = "Waiting...",
        status: Status = .queued,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.itemName = itemName
        self.direction = direction
        self.deviceSerial = deviceSerial
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.expectedBytes = expectedBytes
        self.progress = progress
        self.detailText = detailText
        self.status = status
        self.createdAt = createdAt
    }
}
