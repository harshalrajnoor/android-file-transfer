import XCTest
@testable import AndroidFileTransfer

final class ADBParserTests: XCTestCase {
    func testParseDevicesWiredWirelessAndStates() {
        let output = """
        * daemon not running; starting now at tcp:5037
        * daemon started successfully
        List of devices attached
        R5CX123456A            device usb:1-1 product:dm3qxxx model:SM_S918B device:dm3q transport_id:1
        192.168.1.45:5555      device product:husky model:Pixel_8_Pro device:husky transport_id:2
        adb-R5CX123456A-xy._adb-tls-connect._tcp device product:dm3qxxx model:SM_S918B device:dm3q transport_id:3
        9876543210             unauthorized usb:1-2 transport_id:4
        10.0.0.12:38123        offline transport_id:5
        """

        let devices = ADBParser.parseDevices(output)
        XCTAssertEqual(devices.count, 5)

        XCTAssertEqual(devices[0].serial, "R5CX123456A")
        XCTAssertEqual(devices[0].connectionType, .wired)
        XCTAssertEqual(devices[0].state, .device)
        XCTAssertEqual(devices[0].displayName, "SM S918B")

        XCTAssertEqual(devices[1].serial, "192.168.1.45:5555")
        XCTAssertEqual(devices[1].connectionType, .wireless)
        XCTAssertEqual(devices[1].displayName, "Pixel 8 Pro")

        XCTAssertEqual(devices[2].connectionType, .wireless)
        XCTAssertTrue(devices[2].state.isReady)

        XCTAssertEqual(devices[3].state, .unauthorized)
        XCTAssertFalse(devices[3].state.isReady)

        XCTAssertEqual(devices[4].state, .offline)
        XCTAssertEqual(devices[4].connectionType, .wireless)
    }

    func testParseMDNSServices() {
        let output = """
        List of discovered mdns services
        adb-R5CX123456A-abcdef\t_adb-tls-connect._tcp\t192.168.1.45:41293
        adb-R5CX123456A-pair\t_adb-tls-pairing._tcp\t192.168.1.45:37111
        """

        let services = ADBParser.parseMDNSServices(output)
        XCTAssertEqual(services.count, 2)
        XCTAssertTrue(services[0].isConnectService)
        XCTAssertFalse(services[0].isPairingService)
        XCTAssertEqual(services[0].ipAddress, "192.168.1.45")
        XCTAssertEqual(services[0].port, 41293)

        XCTAssertTrue(services[1].isPairingService)
        XCTAssertEqual(services[1].endpoint, "192.168.1.45:37111")
    }

    func testParseDirectoryListingHandlesSpacesSymlinksAndFormats() {
        let output = """
        total 64
        drwxrwx--x 4 root sdcard_rw 4096 2026-12-05 14:22 .
        drwxr-xr-x 3 root root      4096 2026-12-05 14:22 ..
        drwxrwx--x 5 root sdcard_rw 4096 2026-12-05 10:15 My Vacation Photos
        -rw-rw---- 1 u0_a123 media_rw 2048576 2026-12-05 11:30:45.123456789 +0530 IMG 2026 (1).jpg
        lrwxrwxrwx 1 root root 21 2026-01-01 00:00 sdcard -> /storage/self/primary
        -rw-r--r-- 1 root root 512 Dec  5 09:05 .hidden_config
        """

        let items = ADBParser.parseDirectoryListing(output, parentPath: "/sdcard/")
        XCTAssertEqual(items.count, 4)

        XCTAssertEqual(items[0].name, "My Vacation Photos")
        XCTAssertEqual(items[0].path, "/sdcard/My Vacation Photos")
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertNotNil(items[0].modifiedDate)

        XCTAssertEqual(items[1].name, "IMG 2026 (1).jpg")
        XCTAssertEqual(items[1].size, 2048576)
        XCTAssertFalse(items[1].isDirectory)

        XCTAssertEqual(items[2].name, "sdcard")
        XCTAssertTrue(items[2].isSymlink)
        XCTAssertEqual(items[2].symlinkTarget, "/storage/self/primary")

        XCTAssertEqual(items[3].name, ".hidden_config")
        XCTAssertTrue(items[3].isHidden)
    }

    func testShellEscapingAndPathHelpers() {
        XCTAssertEqual(ADBParser.shellEscape("/sdcard/My 'Cool' File.txt"), "'/sdcard/My '\\''Cool'\\'' File.txt'")
        XCTAssertEqual(ADBParser.normalizePath("/sdcard//Download/"), "/sdcard/Download")
        XCTAssertEqual(ADBParser.joiningPath("/sdcard/", "DCIM"), "/sdcard/DCIM")
        XCTAssertEqual(ADBParser.parentPath(of: "/sdcard/DCIM/Camera"), "/sdcard/DCIM")
        XCTAssertEqual(ADBParser.parentPath(of: "/sdcard"), "/")
        XCTAssertEqual(ADBParser.parseProgressPercentage(from: "[ 64%] /sdcard/video.mp4") ?? -1, 0.64, accuracy: 0.001)
    }

    func testFileItemPreviewCategoriesAndThumbnailSupport() {
        let photo = AndroidFileItem(
            name: "photo.HEIC",
            path: "/sdcard/DCIM/photo.HEIC",
            isDirectory: false,
            isSymlink: false,
            symlinkTarget: nil,
            size: 1024,
            modifiedDate: nil,
            permissions: "-rw-r--r--"
        )
        XCTAssertEqual(photo.previewCategory, .image)
        XCTAssertTrue(photo.supportsInlineThumbnail)

        let pdf = AndroidFileItem(
            name: "doc.pdf",
            path: "/sdcard/Download/doc.pdf",
            isDirectory: false,
            isSymlink: false,
            symlinkTarget: nil,
            size: 2048,
            modifiedDate: nil,
            permissions: "-rw-r--r--"
        )
        XCTAssertEqual(pdf.previewCategory, .pdf)
        XCTAssertTrue(pdf.supportsInlineThumbnail)

        let video = AndroidFileItem(
            name: "20260718_164719.mp4",
            path: "/sdcard/DCIM/Camera/20260718_164719.mp4",
            isDirectory: false,
            isSymlink: false,
            symlinkTarget: nil,
            size: 55_000_000,
            modifiedDate: nil,
            permissions: "-rw-rw----"
        )
        XCTAssertEqual(video.previewCategory, .video)
        XCTAssertTrue(video.supportsInlineThumbnail)

        let log = AndroidFileItem(
            name: "app.log",
            path: "/sdcard/app.log",
            isDirectory: false,
            isSymlink: false,
            symlinkTarget: nil,
            size: 512,
            modifiedDate: nil,
            permissions: "-rw-r--r--"
        )
        XCTAssertEqual(log.previewCategory, .text)
        XCTAssertTrue(log.supportsInlineThumbnail)

        let apk = AndroidFileItem(
            name: "release.apk",
            path: "/sdcard/Download/release.apk",
            isDirectory: false,
            isSymlink: false,
            symlinkTarget: nil,
            size: 4096,
            modifiedDate: nil,
            permissions: "-rw-r--r--"
        )
        XCTAssertEqual(apk.previewCategory, .other)
        XCTAssertFalse(apk.supportsInlineThumbnail)

        let folder = AndroidFileItem(
            name: "DCIM",
            path: "/sdcard/DCIM",
            isDirectory: true,
            isSymlink: false,
            symlinkTarget: nil,
            size: 4096,
            modifiedDate: nil,
            permissions: "drwxr-xr-x"
        )
        XCTAssertEqual(folder.previewCategory, .other)
        XCTAssertFalse(folder.supportsInlineThumbnail)
    }

    @MainActor
    func testClearMacClipboardResetsPasteboardAndStagedState() {
        let manager = ClipboardManager()
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: tempURL.path, contents: Data("hello".utf8))
        defer { try? FileManager.default.removeItem(at: tempURL) }

        manager.publishPulledFilesToPasteboard(
            localURLs: [tempURL],
            sourceSerial: "SERIAL123",
            sourceRemotePaths: ["/sdcard/test.txt"]
        )
        XCTAssertNotNil(manager.activeInternalAndroidSelection())
        XCTAssertFalse(manager.readLocalFileURLsFromPasteboard().isEmpty)

        manager.clearMacClipboard()
        XCTAssertNil(manager.activeInternalAndroidSelection())
        XCTAssertNil(manager.stagedClipboard)
        XCTAssertTrue(manager.readLocalFileURLsFromPasteboard().isEmpty)
        XCTAssertTrue(NSPasteboard.general.pasteboardItems?.isEmpty ?? true)
    }

    @MainActor
    func testAppStateSortingByDateSizeKindExtensionAndFoldersOnTop() {
        let state = AppState()
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let folder = AndroidFileItem(name: "ZFolder", path: "/sdcard/ZFolder", isDirectory: true, isSymlink: false, symlinkTarget: nil, size: 4096, modifiedDate: t1, permissions: "drwxr-xr-x")
        let smallNew = AndroidFileItem(name: "alpha.txt", path: "/sdcard/alpha.txt", isDirectory: false, isSymlink: false, symlinkTarget: nil, size: 100, modifiedDate: t3, permissions: "-rw-r--r--")
        let bigOld = AndroidFileItem(name: "beta.jpg", path: "/sdcard/beta.jpg", isDirectory: false, isSymlink: false, symlinkTarget: nil, size: 5000, modifiedDate: t2, permissions: "-rw-r--r--")

        state.rawItems = [bigOld, smallNew, folder]

        // Default: Name ascending with folders on top
        XCTAssertEqual(state.displayedItems.map(\.name), ["ZFolder", "alpha.txt", "beta.jpg"])

        // Date Modified defaults to Newest First (folders still on top when keepFoldersOnTop == true)
        state.setSort(field: .modified)
        XCTAssertEqual(state.sortField, .modified)
        XCTAssertFalse(state.sortAscending)
        XCTAssertEqual(state.displayedItems.map(\.name), ["ZFolder", "alpha.txt", "beta.jpg"])

        // Toggle Date Modified -> Oldest First; disable keepFoldersOnTop -> folder sorts by t1 first too
        state.setSort(field: .modified)
        XCTAssertTrue(state.sortAscending)
        state.keepFoldersOnTop = false
        XCTAssertEqual(state.displayedItems.map(\.name), ["ZFolder", "beta.jpg", "alpha.txt"])

        // Size defaults to Largest First
        state.keepFoldersOnTop = true
        state.setSort(field: .size)
        XCTAssertFalse(state.sortAscending)
        XCTAssertEqual(state.displayedItems.map(\.name), ["ZFolder", "beta.jpg", "alpha.txt"])

        // File Extension ascending (.jpg before .txt)
        state.setSort(field: .fileExtension)
        XCTAssertTrue(state.sortAscending)
        XCTAssertEqual(state.displayedItems.map(\.name), ["ZFolder", "beta.jpg", "alpha.txt"])
    }
}
