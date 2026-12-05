import SwiftUI

struct TransferQueueBar: View {
    @Bindable var appState: AppState

    var body: some View {
        let tasks = appState.transferManager.tasks
        let latest = tasks.first

        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if let latest {
                    Image(systemName: latest.direction.symbolName)
                        .foregroundStyle(statusColor(latest.status))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(latest.itemName)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            if latest.status == .running {
                                Text("• \(latest.detailText)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text("• \(latest.status.label)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        if latest.status == .running {
                            if latest.progress > 0 {
                                ProgressView(value: latest.progress)
                                    .progressViewStyle(.linear)
                                    .frame(maxWidth: 320)
                            } else {
                                ProgressView()
                                    .progressViewStyle(.linear)
                                    .frame(maxWidth: 320)
                            }
                        }
                    }

                    if latest.status.isActive {
                        Button {
                            appState.transferManager.cancelTask(id: latest.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Cancel Transfer")
                    }
                }

                Spacer()

                if appState.transferManager.activeCount > 0 {
                    Text("\(appState.transferManager.activeCount) active")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button("Transfers (\(tasks.count))") {
                    appState.isTransfersSheetVisible = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if appState.transferManager.hasFinishedTasks {
                    Button("Clear") {
                        appState.transferManager.clearFinished()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.bar)
        }
    }

    private func statusColor(_ status: TransferTask.Status) -> Color {
        switch status {
        case .queued, .running: return .accentColor
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }
}

struct TransferQueueSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("File Transfers")
                    .font(.headline)
                Spacer()
                if appState.transferManager.hasFinishedTasks {
                    Button("Clear Finished") {
                        appState.transferManager.clearFinished()
                    }
                }
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()

            Divider()

            if appState.transferManager.tasks.isEmpty {
                ContentUnavailableView(
                    "No Transfers",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("Copy, paste, or drag files between your Mac and Android device.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(appState.transferManager.tasks) { task in
                    HStack(spacing: 12) {
                        Image(systemName: task.direction.symbolName)
                            .font(.title3)
                            .foregroundStyle(color(for: task.status))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(task.itemName)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(task.direction.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if task.status == .running {
                                if task.progress > 0 {
                                    ProgressView(value: task.progress)
                                } else {
                                    ProgressView()
                                        .progressViewStyle(.linear)
                                }
                            }

                            Text(task.status.isActive ? "\(task.status.label) — \(task.detailText)" : task.status.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if task.status.isActive {
                            Button {
                                appState.transferManager.cancelTask(id: task.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Cancel Transfer")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(width: 540, height: 380)
    }

    private func color(for status: TransferTask.Status) -> Color {
        switch status {
        case .queued, .running: return .accentColor
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }
}
