import SwiftUI
import AsrClonerCore

struct HistoryView: View {
    @ObservedObject var appState: AppState

    private var selectedEntry: RunHistoryEntry? {
        if let id = appState.selectedHistoryID {
            return appState.history.first { $0.id == id }
        }
        return appState.history.first
    }

    var body: some View {
        let _ = appState.language
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.t("history.title", appState.history.count))
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    if !appState.history.isEmpty {
                        AsrActionButton(L10n.t("common.clear"), systemImage: "trash", kind: .secondary) {
                            appState.clearHistory()
                        }
                    }
                }
                .padding(12)
                Divider()

                if appState.history.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "clock")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(L10n.t("history.empty"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(appState.history) { entry in
                                let isSelected = selectedEntry?.id == entry.id
                                Button(action: { appState.selectedHistoryID = entry.id }) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Circle()
                                                .fill(statusColor(entry.status))
                                                .frame(width: 8, height: 8)
                                            Text(entry.taskName)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .lineLimit(1)
                                            Spacer()
                                            if entry.isDryRun {
                                                StatusPill(text: "Dry-Run", color: .blue)
                                            }
                                        }
                                        Text("\(Self.dateFormatter.string(from: entry.startedAt)) · \(L10n.t("history.duration", ByteFormatter.durationString(from: entry.durationSeconds)))")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                                    .cornerRadius(7)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                        .padding(10)
                    }
                }
            }
            .frame(minWidth: 250, idealWidth: 290, maxWidth: 340)

            if let entry = selectedEntry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        CardContainer {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(entry.taskName)
                                        .font(.title3)
                                        .fontWeight(.bold)
                                    Spacer()
                                    StatusPill(
                                        text: entry.status == .succeeded
                                            ? L10n.t("history.status_ok")
                                            : (entry.status == .cancelled ? L10n.t("history.status_cancelled") : L10n.t("history.status_failed", entry.exitCode)),
                                        color: statusColor(entry.status)
                                    )
                                }
                                Text(L10n.t("history.mode", entry.mode.title))
                                    .font(.system(size: 12))
                                Text(L10n.t("history.source", entry.source))
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Text(L10n.t("history.target", entry.target))
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Text(L10n.t(
                                    "history.times",
                                    Self.dateFormatter.string(from: entry.startedAt),
                                    Self.dateFormatter.string(from: entry.finishedAt),
                                    ByteFormatter.durationString(from: entry.durationSeconds)
                                ))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            }
                        }

                        CardContainer {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(L10n.t("history.command_title"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Spacer()
                                    AsrActionButton(L10n.t("common.copy"), systemImage: "doc.on.doc", kind: .secondary) {
                                        appState.copyToClipboard(entry.commandPreview)
                                    }
                                }
                                Text(entry.commandPreview)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(NSColor.textBackgroundColor))
                                    .cornerRadius(6)
                            }
                        }

                        CardContainer {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(L10n.t("history.logs_title"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Spacer()
                                    AsrActionButton(L10n.t("history.copy_logs"), systemImage: "doc.on.doc", kind: .secondary) {
                                        appState.copyToClipboard(entry.logOutput)
                                    }
                                }
                                Text(entry.logOutput.isEmpty ? L10n.t("history.no_output") : entry.logOutput)
                                    .font(.system(size: 11, design: .monospaced))
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(NSColor.textBackgroundColor))
                                    .cornerRadius(6)
                            }
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(L10n.t("history.select_hint"))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func statusColor(_ status: TaskRunStatus) -> Color {
        switch status {
        case .succeeded: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .running: return .blue
        case .idle: return .secondary
        }
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .medium
        return df
    }()
}
