# Android File Transfer (Native macOS)

A native macOS SwiftUI/AppKit application for browsing and transferring files between macOS and Android devices over **ADB (Wired USB & Wireless Wi-Fi)**.

## Features
- **Wired & Wireless ADB Discovery:** Automatically detects USB-connected and Wi-Fi/mDNS-connected Android devices (`adb devices -l`, `adb mdns services`), with built-in wireless pairing (`adb pair`), IP:Port connection (`adb connect`), and USB-to-Wireless switching (`adb tcpip 5555`).
- **Finder-Style File Browser:** Browse `/sdcard` and subfolders in List or Grid view with breadcrumb navigation, Back/Forward history, sorting, search filtering, hidden files toggle, New Folder, Rename, Delete, and Quick Preview on Mac.
- **Copy & Paste (`⌘C` / `⌘V`) & Drag-and-Drop:**
  - Copy files in Finder (`⌘C`) and paste (`⌘V`) directly into an Android folder.
  - Copy Android files (`⌘C`) in the app and paste (`⌘V`) directly into Finder.
  - Drag and drop files in both directions (`Finder ↔ App`), with live byte/percentage transfer progress and cancellation.
- **Safe Device Disconnect (`⏏`):** Checks for active transfers, flushes buffered device writes (`adb shell sync`), and cleanly detaches wireless or wired devices.
- **Apple Icon Theming:** Uses an Icon Composer (`.icon`) bundle supporting macOS Default, Dark, Clear (Liquid Glass), and Tinted appearances.

## Requirements
- macOS 14.0+
- Android Debug Bridge (`adb`), e.g. via Homebrew:
  ```zsh
  brew install android-platform-tools
  ```
- **USB Debugging** or **Wireless Debugging** enabled on your Android device (Developer Options).

## Build & Test
Open `AndroidFileTransfer.xcodeproj` in Xcode and press `⌘R`, or build from the terminal:

```zsh
xcodebuild test -project AndroidFileTransfer.xcodeproj -scheme AndroidFileTransfer -destination "platform=macOS"
xcodebuild build -project AndroidFileTransfer.xcodeproj -scheme AndroidFileTransfer -configuration Release -destination "platform=macOS"
```
