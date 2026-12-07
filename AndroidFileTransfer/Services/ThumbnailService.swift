import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Keeps an `AVURLAsset` and its `ADBStreamingResourceLoader` alive together during playback or thumbnail generation.
final class StreamingMediaAsset: Identifiable {
    let id = UUID()
    let asset: AVURLAsset
    let loader: ADBStreamingResourceLoader

    init(adbPath: String, serial: String, remotePath: String, fileSize: Int64, fileExtension: String) {
        let uti = UTType(filenameExtension: fileExtension)?.identifier ?? UTType.mpeg4Movie.identifier
        let loader = ADBStreamingResourceLoader(
            adbPath: adbPath,
            serial: serial,
            remotePath: remotePath,
            fileSize: fileSize,
            contentType: uti
        )
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension
        let url = URL(string: "aft-adb://media/\(UUID().uuidString).\(ext)")!
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "com.androidfiletransfer.avloader"))
        self.asset = asset
        self.loader = loader
    }

    func cancel() {
        loader.cancelAll()
    }

    deinit {
        loader.cancelAll()
    }
}

/// Serves byte-range requests to `AVURLAsset` via `adb exec-out` so videos stream frames without full downloads.
final class ADBStreamingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let adbPath: String
    private let serial: String
    private let remotePath: String
    private let fileSize: Int64
    private let contentType: String

    private let lock = NSLock()
    private var activeProcesses: [ObjectIdentifier: Process] = [:]
    private var cancelled = false

    init(adbPath: String, serial: String, remotePath: String, fileSize: Int64, contentType: String) {
        self.adbPath = adbPath
        self.serial = serial
        self.remotePath = remotePath
        self.fileSize = fileSize
        self.contentType = contentType
    }

    func cancelAll() {
        lock.lock()
        cancelled = true
        let processes = Array(activeProcesses.values)
        activeProcesses.removeAll()
        lock.unlock()

        for process in processes where process.isRunning {
            process.terminate()
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        lock.lock()
        let isAlreadyCancelled = cancelled
        lock.unlock()
        if isAlreadyCancelled {
            loadingRequest.finishLoading(with: CancellationError())
            return true
        }

        if let infoRequest = loadingRequest.contentInformationRequest {
            infoRequest.contentType = contentType
            infoRequest.contentLength = fileSize
            infoRequest.isByteRangeAccessSupported = true
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }

        let requestedOffset = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        let remainingFile = fileSize - requestedOffset
        let count = dataRequest.requestsAllDataToEndOfResource
            ? remainingFile
            : min(Int64(dataRequest.requestedLength), remainingFile)
        guard count > 0 else {
            loadingRequest.finishLoading()
            return true
        }

        let escaped = ADBParser.shellEscape(ADBParser.normalizePath(remotePath))
        let cmd = "dd if=\(escaped) iflag=skip_bytes,count_bytes skip=\(requestedOffset) count=\(count) status=none 2>/dev/null || (tail -c +\(requestedOffset + 1) \(escaped) | head -c \(count))"
        let key = ObjectIdentifier(loadingRequest)

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: self.adbPath)
            process.arguments = ["-s", self.serial, "exec-out", cmd]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice

            self.lock.lock()
            if self.cancelled {
                self.lock.unlock()
                loadingRequest.finishLoading(with: CancellationError())
                return
            }
            self.activeProcesses[key] = process
            self.lock.unlock()

            do {
                try process.run()
                let handle = pipe.fileHandleForReading
                while true {
                    guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
                        break
                    }
                    self.lock.lock()
                    let keepGoing = !self.cancelled && self.activeProcesses[key] != nil
                    self.lock.unlock()
                    if !keepGoing {
                        break
                    }
                    dataRequest.respond(with: chunk)
                }
                process.waitUntilExit()

                self.lock.lock()
                let stillPending = self.activeProcesses.removeValue(forKey: key) != nil && !self.cancelled
                self.lock.unlock()

                if stillPending {
                    loadingRequest.finishLoading()
                }
            } catch {
                self.lock.lock()
                self.activeProcesses.removeValue(forKey: key)
                self.lock.unlock()
                loadingRequest.finishLoading(with: error)
            }
        }

        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let process = activeProcesses.removeValue(forKey: key)
        lock.unlock()
        if let process, process.isRunning {
            process.terminate()
        }
    }
}

/// Content loaded on-demand for the in-app previewer without triggering user downloads.
enum InAppPreviewContent {
    case image(NSImage, pixelSize: CGSize, byteCount: Int)
    case pdf(PDFDocument, pageCount: Int, byteCount: Int)
    case text(String, isTruncated: Bool, byteCount: Int)
    case media(URL, isVideo: Bool, byteCount: Int)
    case streamingMedia(StreamingMediaAsset, isVideo: Bool)
    case largeConfirmationRequired(byteSize: Int64, category: AndroidFileItem.PreviewCategory)
    case unsupported(kind: String)
}

/// Bounded async semaphore supporting Swift task cancellation while waiting.
private actor AsyncSemaphore {
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        self.available = max(1, limit)
    }

    func wait() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    func signal() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        available += 1
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}

/// Streams and caches inline thumbnails and full in-app previews over `adb exec-out`
/// without creating `TransferManager` download tasks or saving files to user folders.
@MainActor
final class ThumbnailService {
    nonisolated static let thumbnailMaxPixelSize: CGFloat = 240
    private static let maxAutoImageBytes: Int64 = 25 * 1024 * 1024
    private static let maxAutoPDFBytes: Int64 = 15 * 1024 * 1024
    private static let smallVideoDirectThreshold: Int64 = 2 * 1024 * 1024
    private static let streamableVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]
    private static let streamableMediaExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "mp3", "m4a", "wav", "aac"]
    private static let textThumbnailReadLimit = 4096
    private static let textPreviewReadLimit = 512 * 1024
    private static let autoLargeMediaThreshold: Int64 = 30 * 1024 * 1024
    private static let autoLargeImageThreshold: Int64 = 60 * 1024 * 1024

    private struct CachedPreviewImage {
        let image: NSImage
        let pixelSize: CGSize
        let byteCount: Int
    }

    private let adbClient: ADBClient
    private let semaphore = AsyncSemaphore(limit: 3)
    private let memoryThumbnailCache = NSCache<NSString, NSImage>()
    private var previewImageStore: [String: CachedPreviewImage] = [:]
    private var previewImageOrder: [String] = []
    private var inFlightThumbnails: [String: Task<NSImage?, Never>] = [:]

    init(adbClient: ADBClient) {
        self.adbClient = adbClient
        memoryThumbnailCache.countLimit = 400
        memoryThumbnailCache.totalCostLimit = 80 * 1024 * 1024
    }

    var diskThumbnailDirectory: URL {
        cacheRootURL.appendingPathComponent("Thumbnails", isDirectory: true)
    }

    var ephemeralMediaDirectory: URL {
        cacheRootURL.appendingPathComponent("PreviewMedia", isDirectory: true)
    }

    private var cacheRootURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("AndroidFileTransfer", isDirectory: true)
    }

    /// Returns an in-memory cached thumbnail immediately if available (zero I/O).
    func cachedThumbnail(for item: AndroidFileItem, serial: String) -> NSImage? {
        let key = cacheKey(for: item, serial: serial)
        return memoryThumbnailCache.object(forKey: key as NSString)
    }

    /// Returns a cached or freshly streamed thumbnail for an Android file, or `nil` if unsupported/unavailable.
    func thumbnail(for item: AndroidFileItem, serial: String) async -> NSImage? {
        guard item.supportsInlineThumbnail, item.size > 0 else { return nil }
        guard shouldAutoFetchThumbnail(for: item) else { return nil }

        let key = cacheKey(for: item, serial: serial)
        if let cached = memoryThumbnailCache.object(forKey: key as NSString) {
            return cached
        }

        if let existingTask = inFlightThumbnails[key] {
            return await existingTask.value
        }

        let diskURL = diskThumbnailURL(forKey: key)
        let adbClient = self.adbClient
        let semaphore = self.semaphore
        let ephemeralDir = self.ephemeralMediaDirectory

        let task = Task<NSImage?, Never> {
            // 1. Check disk thumbnail cache off main actor
            if let diskImage = await Task.detached(priority: .utility, operation: {
                Self.loadImageFromDisk(url: diskURL)
            }).value {
                return diskImage
            }

            // 2. Acquire bounded concurrency slot before hitting ADB
            do {
                try await semaphore.wait()
            } catch {
                return nil
            }
            defer {
                Task { await semaphore.signal() }
            }

            if Task.isCancelled { return nil }

            let renderedCG: CGImage?
            switch item.previewCategory {
            case .image:
                guard let result = try? await adbClient.readFileData(serial: serial, remotePath: item.path),
                      !result.data.isEmpty else {
                    return nil
                }
                renderedCG = await Task.detached(priority: .utility) {
                    Self.decodeThumbnailCGImage(from: result.data, maxPixelSize: Self.thumbnailMaxPixelSize)
                }.value

            case .pdf:
                guard let result = try? await adbClient.readFileData(serial: serial, remotePath: item.path),
                      !result.data.isEmpty else {
                    return nil
                }
                renderedCG = await Task.detached(priority: .utility) {
                    Self.renderPDFThumbnailCGImage(from: result.data, maxPixelSize: Self.thumbnailMaxPixelSize)
                }.value

            case .text:
                guard let result = try? await adbClient.readFileData(
                    serial: serial,
                    remotePath: item.path,
                    maxBytes: Self.textThumbnailReadLimit
                ), !result.data.isEmpty else {
                    return nil
                }
                renderedCG = await Task.detached(priority: .utility) {
                    Self.renderTextThumbnailCGImage(from: result.data, maxPixelSize: Self.thumbnailMaxPixelSize)
                }.value

            case .video:
                if item.size <= Self.smallVideoDirectThreshold {
                    guard let result = try? await adbClient.readFileData(serial: serial, remotePath: item.path),
                          !result.data.isEmpty else {
                        return nil
                    }
                    renderedCG = await Self.renderVideoThumbnailCGImage(
                        from: result.data,
                        fileExtension: item.fileExtension,
                        tempDirectory: ephemeralDir,
                        maxPixelSize: Self.thumbnailMaxPixelSize
                    )
                } else if let adbPath = await adbClient.resolveADBPath() {
                    renderedCG = await Self.renderStreamingVideoThumbnailCGImage(
                        adbPath: adbPath,
                        serial: serial,
                        item: item,
                        maxPixelSize: Self.thumbnailMaxPixelSize
                    )
                } else {
                    renderedCG = nil
                }

            case .audio, .other:
                renderedCG = nil
            }

            guard let cgImage = renderedCG else { return nil }

            await Task.detached(priority: .utility) {
                Self.saveThumbnailToDisk(cgImage: cgImage, url: diskURL)
            }.value

            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }

        inFlightThumbnails[key] = task
        let image = await task.value
        inFlightThumbnails[key] = nil

        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            memoryThumbnailCache.setObject(image, forKey: key as NSString, cost: max(cost, 1))
        }
        return image
    }

    /// Loads full in-app preview content for the selected item without using `TransferManager`.
    func loadPreview(
        for item: AndroidFileItem,
        serial: String,
        allowLargeLoad: Bool = false
    ) async throws -> InAppPreviewContent {
        if item.isDirectory {
            return .unsupported(kind: "Folder")
        }

        let key = cacheKey(for: item, serial: serial)

        switch item.previewCategory {
        case .image:
            if let cached = previewImageStore[key] {
                return .image(cached.image, pixelSize: cached.pixelSize, byteCount: cached.byteCount)
            }
            if !allowLargeLoad && item.size > Self.autoLargeImageThreshold {
                return .largeConfirmationRequired(byteSize: item.size, category: .image)
            }
            let result = try await adbClient.readFileData(serial: serial, remotePath: item.path)
            guard let decoded = await Task.detached(priority: .userInitiated, operation: {
                Self.decodePreviewCGImage(from: result.data, maxPixelSize: 4096)
            }).value else {
                return .unsupported(kind: item.kindDescription)
            }
            let nsImage = NSImage(
                cgImage: decoded.cgImage,
                size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
            )
            storePreviewImage(
                CachedPreviewImage(image: nsImage, pixelSize: decoded.originalPixelSize, byteCount: result.data.count),
                forKey: key
            )
            return .image(nsImage, pixelSize: decoded.originalPixelSize, byteCount: result.data.count)

        case .pdf:
            if !allowLargeLoad && item.size > Self.autoLargeMediaThreshold {
                return .largeConfirmationRequired(byteSize: item.size, category: .pdf)
            }
            let result = try await adbClient.readFileData(serial: serial, remotePath: item.path)
            guard let document = PDFDocument(data: result.data) else {
                return .unsupported(kind: item.kindDescription)
            }
            return .pdf(document, pageCount: document.pageCount, byteCount: result.data.count)

        case .text:
            let result = try await adbClient.readFileData(
                serial: serial,
                remotePath: item.path,
                maxBytes: Self.textPreviewReadLimit
            )
            let decodedText = Self.decodeText(from: result.data)
            return .text(
                decodedText,
                isTruncated: result.wasTruncated || item.size > Int64(Self.textPreviewReadLimit),
                byteCount: result.data.count
            )

        case .video, .audio:
            if Self.streamableMediaExtensions.contains(item.fileExtension),
               item.size > 0,
               let adbPath = await adbClient.resolveADBPath() {
                let streamingAsset = StreamingMediaAsset(
                    adbPath: adbPath,
                    serial: serial,
                    remotePath: item.path,
                    fileSize: item.size,
                    fileExtension: item.fileExtension
                )
                return .streamingMedia(streamingAsset, isVideo: item.previewCategory == .video)
            }
            if !allowLargeLoad && item.size > Self.autoLargeMediaThreshold {
                return .largeConfirmationRequired(byteSize: item.size, category: item.previewCategory)
            }
            let result = try await adbClient.readFileData(serial: serial, remotePath: item.path)
            let ext = item.fileExtension.isEmpty ? "dat" : item.fileExtension
            let dir = ephemeralMediaDirectory
            let fileURL = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
                try result.data.write(to: url, options: .atomic)
                return url
            }.value
            return .media(fileURL, isVideo: item.previewCategory == .video, byteCount: result.data.count)

        case .other:
            return .unsupported(kind: item.kindDescription)
        }
    }

    func cancelPendingThumbnails() {
        for (_, task) in inFlightThumbnails {
            task.cancel()
        }
        inFlightThumbnails.removeAll()
    }

    func cleanupEphemeralMedia() {
        let dir = ephemeralMediaDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func clearAllCaches() {
        memoryThumbnailCache.removeAllObjects()
        previewImageStore.removeAll()
        previewImageOrder.removeAll()
        for (_, task) in inFlightThumbnails {
            task.cancel()
        }
        inFlightThumbnails.removeAll()

        let thumbDir = diskThumbnailDirectory
        let mediaDir = ephemeralMediaDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: thumbDir)
            try? FileManager.default.removeItem(at: mediaDir)
        }
    }

    // MARK: - Helpers

    private func shouldAutoFetchThumbnail(for item: AndroidFileItem) -> Bool {
        switch item.previewCategory {
        case .image:
            return item.size <= Self.maxAutoImageBytes
        case .pdf:
            return item.size <= Self.maxAutoPDFBytes
        case .video:
            return Self.streamableVideoExtensions.contains(item.fileExtension)
        case .text:
            return true
        case .audio, .other:
            return false
        }
    }

    private func cacheKey(for item: AndroidFileItem, serial: String) -> String {
        let mtime = Int64(item.modifiedDate?.timeIntervalSince1970 ?? 0)
        return "\(serial)|\(item.path)|\(item.size)|\(mtime)"
    }

    private func diskThumbnailURL(forKey key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskThumbnailDirectory.appendingPathComponent("\(hex).png")
    }

    private func storePreviewImage(_ value: CachedPreviewImage, forKey key: String) {
        previewImageStore[key] = value
        previewImageOrder.removeAll { $0 == key }
        previewImageOrder.append(key)
        while previewImageOrder.count > 16 {
            let oldest = previewImageOrder.removeFirst()
            previewImageStore.removeValue(forKey: oldest)
        }
    }

    // MARK: - Off-Main Decoding & Rendering

    nonisolated private static func loadImageFromDisk(url: URL) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    nonisolated private static func saveThumbnailToDisk(cgImage: CGImage, url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
        try? pngData.write(to: url, options: .atomic)
    }

    nonisolated private static func decodeThumbnailCGImage(from data: Data, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated private static func decodePreviewCGImage(
        from data: Data,
        maxPixelSize: CGFloat
    ) -> (cgImage: CGImage, originalPixelSize: CGSize)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        var originalSize = CGSize(width: cgImage.width, height: cgImage.height)
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat {
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            if (5...8).contains(orientation) {
                originalSize = CGSize(width: height, height: width)
            } else {
                originalSize = CGSize(width: width, height: height)
            }
        }
        return (cgImage, originalSize)
    }

    nonisolated private static func renderPDFThumbnailCGImage(from data: Data, maxPixelSize: CGFloat) -> CGImage? {
        guard let doc = PDFDocument(data: data),
              let page = doc.page(at: 0) else {
            return nil
        }
        let thumb = page.thumbnail(of: NSSize(width: maxPixelSize, height: maxPixelSize), for: .mediaBox)
        return thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    nonisolated private static func renderTextThumbnailCGImage(from data: Data, maxPixelSize: CGFloat) -> CGImage? {
        let text = decodeText(from: data)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let snippetLines = text.components(separatedBy: .newlines).prefix(10)
        let snippet = snippetLines.joined(separator: "\n")

        let width = Int(maxPixelSize * 0.78)
        let height = Int(maxPixelSize)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        NSColor.white.setFill()
        bounds.fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor(white: 0.18, alpha: 1.0),
            .paragraphStyle: paragraph
        ]
        let textRect = bounds.insetBy(dx: 14, dy: 14)
        (snippet as NSString).draw(in: textRect, withAttributes: attrs)

        return rep.cgImage
    }

    private static func renderVideoThumbnailCGImage(
        from data: Data,
        fileExtension: String,
        tempDirectory: URL,
        maxPixelSize: CGFloat
    ) async -> CGImage? {
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension
        return await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            let tempURL = tempDirectory.appendingPathComponent("thumb-\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            do {
                try data.write(to: tempURL, options: .atomic)
            } catch {
                return nil
            }

            let asset = AVURLAsset(url: tempURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)

            return try? await generator.image(at: .zero).image
        }.value
    }

    private static func renderStreamingVideoThumbnailCGImage(
        adbPath: String,
        serial: String,
        item: AndroidFileItem,
        maxPixelSize: CGFloat
    ) async -> CGImage? {
        let streaming = StreamingMediaAsset(
            adbPath: adbPath,
            serial: serial,
            remotePath: item.path,
            fileSize: item.size,
            fileExtension: item.fileExtension
        )
        return await withTaskCancellationHandler {
            let generator = AVAssetImageGenerator(asset: streaming.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
            defer { streaming.cancel() }
            return try? await generator.image(at: .zero).image
        } onCancel: {
            streaming.cancel()
        }
    }

    nonisolated private static func decodeText(from data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        return String(decoding: data, as: UTF8.self)
    }
}
