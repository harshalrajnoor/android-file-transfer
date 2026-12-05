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

    var symbolName: String {
        if isDirectory {
            return isSymlink ? "folder.badge.gearshape" : "folder.fill"
        }
        switch fileExtension {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "raw", "dng", "svg":
            return "photo"
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
            return "film"
        case "mp3", "m4a", "flac", "wav", "ogg", "aac", "opus":
            return "music.note"
        case "pdf":
            return "doc.richtext"
        case "txt", "md", "log", "json", "xml", "csv", "yaml", "yml":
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
