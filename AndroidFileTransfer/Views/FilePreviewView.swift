import AppKit
import AVKit
import PDFKit
import SwiftUI

/// Renders an inline file thumbnail streamed via `ThumbnailService`, falling back to its SF Symbol.
struct FileThumbnailView: View {
    let item: AndroidFileItem
    let appState: AppState
    let size: CGSize
    let cornerRadius: CGFloat
    var showTextThumbnails: Bool = true
    var symbolFontSize: CGFloat = 14

    @State private var thumbnail: NSImage?

    private var shouldFetch: Bool {
        guard item.supportsInlineThumbnail, item.size > 0 else { return false }
        if !showTextThumbnails && item.previewCategory == .text {
            return false
        }
        return appState.selectedDevice?.state.isReady == true
    }

    private var taskKey: String {
        let serial = appState.selectedDevice?.serial ?? ""
        let mtime = Int64(item.modifiedDate?.timeIntervalSince1970 ?? 0)
        return "\(serial)|\(item.path)|\(item.size)|\(mtime)|\(showTextThumbnails)"
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                let isDocumentCard = item.previewCategory == .text || item.previewCategory == .pdf
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: isDocumentCard ? .fit : .fill)
                    .frame(width: size.width, height: size.height)
                    .background(isDocumentCard ? Color.white : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if item.previewCategory == .video && size.width >= 40 {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white)
                                .shadow(radius: 2)
                                .padding(4)
                        }
                    }
            } else {
                Image(systemName: item.symbolName)
                    .font(.system(size: symbolFontSize))
                    .foregroundStyle(item.isDirectory ? Color.accentColor : Color.secondary)
                    .frame(width: size.width, height: size.height)
            }
        }
        .task(id: taskKey) {
            thumbnail = nil
            guard shouldFetch, let serial = appState.selectedDevice?.serial else { return }
            let loaded = await appState.thumbnailService.thumbnail(for: item, serial: serial)
            if !Task.isCancelled {
                thumbnail = loaded
            }
        }
    }
}

/// Shared preview loader & renderer used by both the modal Quick-Preview and the side Inspector pane.
struct FilePreviewContentView: View {
    let item: AndroidFileItem
    @Bindable var appState: AppState
    let compact: Bool
    @Binding var zoomScale: CGFloat
    @Binding var metadataSubtitle: String

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var content: InAppPreviewContent?
    @State private var allowLargeLoad = false
    @State private var loadTrigger = UUID()

    private var loadTaskKey: String {
        let serial = appState.selectedDevice?.serial ?? ""
        return "\(serial)|\(item.path)|\(item.size)|\(allowLargeLoad)|\(loadTrigger)"
    }

    var body: some View {
        ZStack {
            if isLoading {
                if let serial = appState.selectedDevice?.serial,
                   let cachedThumb = appState.thumbnailService.cachedThumbnail(for: item, serial: serial) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: cachedThumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(compact ? 8 : 16)
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading full preview...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(12)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading preview...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Preview Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") {
                        loadTrigger = UUID()
                    }
                }
            } else if let content {
                switch content {
                case .image(let image, let pixelSize, _):
                    ImagePreviewCanvas(image: image, zoomScale: $zoomScale, compact: compact)
                        .onAppear {
                            let w = Int(pixelSize.width)
                            let h = Int(pixelSize.height)
                            metadataSubtitle = "\(w) × \(h) • \(item.formattedSize)"
                        }

                case .pdf(let document, let pageCount, _):
                    PDFKitView(document: document)
                        .onAppear {
                            metadataSubtitle = "\(pageCount) page\(pageCount == 1 ? "" : "s") • \(item.formattedSize)"
                        }

                case .text(let text, let isTruncated, _):
                    TextPreviewPane(text: text, isTruncated: isTruncated, totalSize: item.formattedSize)
                        .onAppear {
                            metadataSubtitle = "\(item.kindDescription) • \(item.formattedSize)"
                        }

                case .media(let url, _, _):
                    MediaPlayerPane(url: url, streamingAsset: nil)
                        .onAppear {
                            metadataSubtitle = "\(item.kindDescription) • \(item.formattedSize)"
                        }

                case .streamingMedia(let streamingAsset, _):
                    MediaPlayerPane(url: nil, streamingAsset: streamingAsset)
                        .onAppear {
                            metadataSubtitle = "\(item.kindDescription) • \(item.formattedSize)"
                        }

                case .largeConfirmationRequired(let byteSize, _):
                    let sizeText = ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
                    ContentUnavailableView {
                        Label("Large File Preview", systemImage: item.symbolName)
                    } description: {
                        Text("\(item.name) is \(sizeText). Load preview directly in the app?")
                    } actions: {
                        Button("Load Preview (\(sizeText))") {
                            allowLargeLoad = true
                        }
                        .buttonStyle(.borderedProminent)
                    }

                case .unsupported(let kind):
                    UnsupportedPreviewPane(item: item, kind: kind, appState: appState)
                }
            }
        }
        .task(id: loadTaskKey) {
            await fetchPreview()
        }
        .onChange(of: item.id) { _, _ in
            allowLargeLoad = false
            zoomScale = 1.0
            metadataSubtitle = "\(item.kindDescription) • \(item.formattedSize)"
        }
    }

    private func fetchPreview() async {
        guard let serial = appState.selectedDevice?.serial else {
            isLoading = false
            errorMessage = "Device is not connected."
            return
        }
        isLoading = true
        errorMessage = nil
        metadataSubtitle = "\(item.kindDescription) • \(item.formattedSize)"
        do {
            let loaded = try await appState.thumbnailService.loadPreview(
                for: item,
                serial: serial,
                allowLargeLoad: allowLargeLoad
            )
            if !Task.isCancelled {
                content = loaded
                isLoading = false
            }
        } catch is CancellationError {
            // Superseded by another selection
        } catch ADBError.cancelled {
            // Superseded
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }
}

/// Full-window sheet previewer with Next/Previous navigation, zoom, PDF/text/media viewers, and zero required downloads.
struct FilePreviewModalView: View {
    @Bindable var appState: AppState
    let initialItem: AndroidFileItem

    @Environment(\.dismiss) private var dismiss
    @State private var zoomScale: CGFloat = 1.0
    @State private var metadataSubtitle: String = ""

    private var currentItem: AndroidFileItem {
        appState.previewingItem ?? initialItem
    }

    init(appState: AppState, item: AndroidFileItem) {
        self.appState = appState
        self.initialItem = item
        self._metadataSubtitle = State(initialValue: "\(item.kindDescription) • \(item.formattedSize)")
    }

    private var navigableFiles: [AndroidFileItem] {
        appState.displayedItems.filter { !$0.isDirectory }
    }

    private var currentIndex: Int? {
        navigableFiles.firstIndex(where: { $0.id == currentItem.id })
    }

    private var canGoPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0
    }

    private var canGoNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < navigableFiles.count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button {
                        step(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!canGoPrevious)
                    .help("Previous File (←)")

                    Button {
                        step(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!canGoNext)
                    .help("Next File (→)")
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(currentItem.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(metadataSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if currentItem.previewCategory == .image {
                    HStack(spacing: 4) {
                        Button {
                            zoomScale = max(0.25, zoomScale - 0.25)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        .help("Zoom Out")

                        Button(zoomScale == 1.0 ? "Fit" : "\(Int((zoomScale * 100).rounded()))%") {
                            zoomScale = 1.0
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Reset Zoom")

                        Button {
                            zoomScale = min(4.0, zoomScale + 0.25)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                        .help("Zoom In")
                    }
                }

                Menu {
                    Button("Copy to Mac Clipboard (⌘C)") {
                        appState.selectedItemIDs = [currentItem.id]
                        appState.copySelectedToClipboard()
                    }
                    Button("Save to Mac...") {
                        appState.selectedItemIDs = [currentItem.id]
                        appState.downloadSelectedViaSavePanel()
                    }
                    Divider()
                    Button("Open in External App...") {
                        Task { await appState.previewItemOnMac(currentItem) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .help("File Actions")

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            FilePreviewContentView(
                item: currentItem,
                appState: appState,
                compact: false,
                zoomScale: $zoomScale,
                metadataSubtitle: $metadataSubtitle
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, idealWidth: 880, minHeight: 520, idealHeight: 660)
        .onDisappear {
            appState.thumbnailService.cleanupEphemeralMedia()
        }
    }

    private func step(by delta: Int) {
        appState.stepPreview(by: delta)
    }
}

/// Right-hand inspector pane showing live preview + metadata as files are clicked in the browser.
struct FilePreviewInspectorView: View {
    @Bindable var appState: AppState
    @State private var zoomScale: CGFloat = 1.0
    @State private var metadataSubtitle: String = ""

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Preview")
                    .font(.headline)
                Spacer()
                if let item = singleSelectedItem, !item.isDirectory {
                    Button {
                        appState.openInAppPreview(item)
                    } label: {
                        Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain)
                    .help("Open Full In-App Preview (Space)")
                }
                Button {
                    appState.isPreviewPaneVisible = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Hide Preview Pane")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            if let item = singleSelectedItem {
                if item.isDirectory {
                    VStack(spacing: 10) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 52))
                            .foregroundStyle(Color.accentColor)
                        Text(item.name)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text(item.kindDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FilePreviewContentView(
                        item: item,
                        appState: appState,
                        compact: true,
                        zoomScale: $zoomScale,
                        metadataSubtitle: $metadataSubtitle
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(2)
                        LabeledContent("Kind", value: item.kindDescription)
                        LabeledContent("Size", value: item.formattedSize)
                        if let date = item.modifiedDate {
                            LabeledContent("Modified", value: Self.dateFormatter.string(from: date))
                        }
                        if !metadataSubtitle.isEmpty && item.previewCategory == .image {
                            LabeledContent("Info", value: metadataSubtitle)
                        }
                    }
                    .font(.caption)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
                }
            } else if appState.selectedItems.count > 1 {
                let totalBytes = appState.selectedItems.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
                ContentUnavailableView {
                    Label("\(appState.selectedItems.count) Items Selected", systemImage: "doc.on.doc")
                } description: {
                    Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                }
            } else {
                ContentUnavailableView {
                    Label("No Selection", systemImage: "eye")
                } description: {
                    Text("Click an image or file to preview it here without downloading.")
                }
            }
        }
        .frame(width: 290)
    }

    private var singleSelectedItem: AndroidFileItem? {
        guard appState.selectedItems.count == 1 else { return nil }
        return appState.selectedItems.first
    }
}

// MARK: - Subviews

private struct ImagePreviewCanvas: View {
    let image: NSImage
    @Binding var zoomScale: CGFloat
    let compact: Bool

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: max(geo.size.width - (compact ? 16 : 32), 60) * zoomScale,
                        height: max(geo.size.height - (compact ? 16 : 32), 60) * zoomScale
                    )
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
            .onTapGesture(count: 2) {
                if !compact {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        zoomScale = zoomScale == 1.0 ? 2.0 : 1.0
                    }
                }
            }
        }
    }
}

private struct TextPreviewPane: View {
    let text: String
    let isTruncated: Bool
    let totalSize: String

    var body: some View {
        VStack(spacing: 0) {
            if isTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("Showing first 512 KB of \(totalSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy Snippet") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
                Divider()
            }

            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
    }
}

private struct MediaPlayerPane: View {
    let url: URL?
    let streamingAsset: StreamingMediaAsset?
    @State private var player: AVPlayer?
    @State private var activeStreamingAsset: StreamingMediaAsset?

    private var sourceKey: String {
        if let streamingAsset {
            return "stream-\(streamingAsset.id.uuidString)"
        }
        return url?.absoluteString ?? ""
    }

    var body: some View {
        Group {
            if let player {
                AVPlayerViewWrapper(player: player)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            startPlayback()
        }
        .onChange(of: sourceKey) { _, _ in
            stopPlayback()
            startPlayback()
        }
        .onDisappear {
            stopPlayback()
        }
    }

    private func startPlayback() {
        if let streamingAsset {
            activeStreamingAsset = streamingAsset
            let item = AVPlayerItem(asset: streamingAsset.asset)
            item.preferredForwardBufferDuration = 5.0
            let avPlayer = AVPlayer(playerItem: item)
            player = avPlayer
            avPlayer.play()
        } else if let url {
            let avPlayer = AVPlayer(url: url)
            player = avPlayer
            avPlayer.play()
        }
    }

    private func stopPlayback() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        activeStreamingAsset?.cancel()
        activeStreamingAsset = nil
    }
}

/// Uses AppKit's `AVPlayerView` directly to avoid `_AVKit_SwiftUI.VideoPlayer` Swift runtime metadata crashes.
private struct AVPlayerViewWrapper: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

private struct UnsupportedPreviewPane: View {
    let item: AndroidFileItem
    let kind: String
    @Bindable var appState: AppState

    var body: some View {
        ContentUnavailableView {
            Label(item.name, systemImage: item.symbolName)
        } description: {
            Text("\(kind) • \(item.formattedSize)\nIn-app preview is not available for this file format.")
        } actions: {
            Button("Open in External App...") {
                Task { await appState.previewItemOnMac(item) }
            }
            Button("Save to Mac...") {
                appState.selectedItemIDs = [item.id]
                appState.downloadSelectedViaSavePanel()
            }
        }
    }
}

private struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document {
            nsView.document = document
        }
    }
}
