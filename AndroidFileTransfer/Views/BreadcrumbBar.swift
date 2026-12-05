import SwiftUI

struct BreadcrumbBar: View {
    @Bindable var appState: AppState
    @State private var isEditingPath = false
    @State private var editablePathText = ""

    private struct PathSegment: Identifiable {
        let title: String
        let fullPath: String
        var id: String { fullPath }
    }

    private var segments: [PathSegment] {
        let normalized = ADBParser.normalizePath(appState.currentPath)
        if normalized == "/" {
            return [PathSegment(title: "/", fullPath: "/")]
        }
        let parts = normalized.split(separator: "/").map(String.init)
        var result: [PathSegment] = [PathSegment(title: "/", fullPath: "/")]
        var running = ""
        for part in parts {
            running += "/\(part)"
            result.append(PathSegment(title: part, fullPath: running))
        }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            if isEditingPath {
                TextField("Path", text: $editablePathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .onSubmit {
                        let target = editablePathText
                        isEditingPath = false
                        Task { await appState.loadDirectory(target, recordHistory: true) }
                    }

                Button("Go") {
                    let target = editablePathText
                    isEditingPath = false
                    Task { await appState.loadDirectory(target, recordHistory: true) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Cancel") {
                    isEditingPath = false
                }
                .controlSize(.small)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                Task { await appState.loadDirectory(segment.fullPath, recordHistory: true) }
                            } label: {
                                Text(segment.title)
                                    .font(.callout)
                                    .fontWeight(index == segments.count - 1 ? .semibold : .regular)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        index == segments.count - 1
                                        ? Color.secondary.opacity(0.14)
                                        : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer()

                if appState.isLoadingDirectory {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    editablePathText = appState.currentPath
                    isEditingPath = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Type Path Directly")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
