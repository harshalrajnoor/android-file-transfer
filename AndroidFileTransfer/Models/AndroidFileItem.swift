import Foundation
import UniformTypeIdentifiers

/// Represents a file, folder, or symbolic link inside an Android device filesystem.
struct AndroidFileItem: Identifiable, Hashable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymlink: Bool
    let symlinkTarget: String?
    let size: Int64
    let modifiedDate: Date?
    let permissions: String

    var id: String { path }

    var isHidden: Bool {
        name.hasPrefix(".")
    }

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var sortableModifiedDate: Date {
        modifiedDate ?? .distantPast
    }

    var sortableSize: Int64 {
        isDirectory ? -1 : size
    }

    /// True if navigating into this item should enter a directory (either a real directory or a symlink without an extension / pointing to a directory).
    var isNavigableDirectory: Bool {
        isDirectory
    }

    var formattedSize: String {
        if isDirectory { return "--" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var kindDescription: String {
        if isDirectory {
            return isSymlink ? "Alias Folder" : "Folder"
        }
        if isSymlink {
            return "Symbolic Link"
        }
        let ext = fileExtension
        if ext.isEmpty { return "Document" }
        if ext == "apk" { return "Android Package" }
        if let utType = UTType(filenameExtension: ext),
           let localized = utType.localizedDescription {
            return localized.capitalized
        }
        return "\(ext.uppercased()) File"
    }

    enum PreviewCategory: Sendable, Equatable {
        case image
        case pdf
        case text
        case video
        case audio
        case other
    }

    var previewCategory: PreviewCategory {
        if isDirectory { return .other }
        switch fileExtension {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "raw", "dng", "arw", "cr2", "nef", "orf", "rw2":
            return .image
        case "pdf":
            return .pdf
        case "txt", "md", "markdown", "log", "json", "xml", "csv", "tsv", "yaml", "yml",
             "ini", "conf", "cfg", "properties", "toml", "sh", "bash", "zsh", "py",
             "swift", "kt", "kts", "java", "js", "jsx", "ts", "tsx", "html", "htm",
             "css", "sql", "c", "cpp", "h", "hpp", "rs", "go", "rb", "php", "gradle", "env", "svg":
            return .text
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
            return .video
        case "mp3", "m4a", "flac", "wav", "ogg", "aac", "opus":
            return .audio
        default:
            return .other
        }
    }

    /// True if this file can generate an inline thumbnail in the browser without downloading to user storage.
    var supportsInlineThumbnail: Bool {
        guard !isDirectory else { return false }
        switch previewCategory {
        case .image, .pdf, .text, .video:
            return true
        case .audio, .other:
            return false
        }
    }

    var symbolName: String {
        if isDirectory {
            return isSymlink ? "folder.badge.gearshape" : "folder.fill"
        }
        switch fileExtension {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "raw", "dng", "arw", "cr2", "nef", "orf", "rw2", "svg":
            return "photo"
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
            return "film"
        case "mp3", "m4a", "flac", "wav", "ogg", "aac", "opus":
            return "music.note"
        case "pdf":
            return "doc.richtext"
        case "txt", "md", "markdown", "log", "json", "xml", "csv", "tsv", "yaml", "yml",
             "ini", "conf", "cfg", "properties", "toml", "sh", "bash", "zsh", "py",
             "swift", "kt", "kts", "java", "js", "jsx", "ts", "tsx", "html", "htm",
             "css", "sql", "c", "cpp", "h", "hpp", "rs", "go", "rb", "php", "gradle", "env":
            return "doc.text"
        case "zip", "tar", "gz", "bz2", "xz", "7z", "rar":
            return "doc.zipper"
        case "apk", "aab":
            return "shippingbox"
        default:
            return "doc"
        }
    }
}

/// Quick-access Android storage locations shown in the sidebar.
struct AndroidQuickLocation: Identifiable, Hashable, Sendable {
    let title: String
    let path: String
    let symbolName: String

    var id: String { path }

    static let defaults: [AndroidQuickLocation] = [
        AndroidQuickLocation(title: "Internal Storage", path: "/sdcard", symbolName: "internaldrive"),
        AndroidQuickLocation(title: "Download", path: "/sdcard/Download", symbolName: "arrow.down.circle"),
        AndroidQuickLocation(title: "DCIM (Camera)", path: "/sdcard/DCIM", symbolName: "camera"),
        AndroidQuickLocation(title: "Pictures", path: "/sdcard/Pictures", symbolName: "photo.on.rectangle"),
        AndroidQuickLocation(title: "Movies", path: "/sdcard/Movies", symbolName: "film"),
        AndroidQuickLocation(title: "Music", path: "/sdcard/Music", symbolName: "music.note"),
        AndroidQuickLocation(title: "Documents", path: "/sdcard/Documents", symbolName: "doc")
    ]
}
