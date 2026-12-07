import AppKit
import Foundation

/// Bridges macOS `NSPasteboard` file copy/paste with Android remote items.
@MainActor
final class ClipboardManager {
    struct StagedAndroidClipboard: Sendable {
        let serial: String
        let remotePaths: [String]
        let pasteboardChangeCount: Int
    }

    private(set) var stagedClipboard: StagedAndroidClipboard?

    var stagingRootURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appendingPathComponent("AndroidFileTransfer", isDirectory: true)
            .appendingPathComponent("Clipboard", isDirectory: true)
    }

    func createFreshStagingFolder() -> URL {
        cleanupOldStagingFolders()
        return stagingRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Writes local file URLs (pulled from Android) to `NSPasteboard.general` so `⌘V` works in Finder.
    func publishPulledFilesToPasteboard(
        localURLs: [URL],
        sourceSerial: String,
        sourceRemotePaths: [String]
    ) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(localURLs as [NSURL])
        stagedClipboard = StagedAndroidClipboard(
            serial: sourceSerial,
            remotePaths: sourceRemotePaths,
            pasteboardChangeCount: pasteboard.changeCount
        )
    }

    /// Checks whether the current system pasteboard still holds the items copied inside this app.
    func activeInternalAndroidSelection() -> StagedAndroidClipboard? {
        guard let stagedClipboard else { return nil }
        if NSPasteboard.general.changeCount == stagedClipboard.pasteboardChangeCount {
            return stagedClipboard
        }
        return nil
    }

    /// Reads local file/folder URLs currently copied in Finder or another macOS app.
    func readLocalFileURLsFromPasteboard() -> [URL] {
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Clears the macOS system clipboard (`NSPasteboard.general`) and resets any staged internal selection.
    func clearMacClipboard() {
        NSPasteboard.general.clearContents()
        stagedClipboard = nil
    }

    func cleanupOldStagingFolders(maxAgeSeconds: TimeInterval = 3600) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: stagingRootURL,
            includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.creationDateKey])
            if let created = values?.creationDate, created < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }
}
