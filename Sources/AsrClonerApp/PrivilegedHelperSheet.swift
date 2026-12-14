import SwiftUI
import AsrClonerCore

struct PrivilegedHelperSheet: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let _ = appState.language
        let daemon = appState.helperDaemonStatus

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: daemon != nil ? "checkmark.shield.fill" : "key.fill")
                    .font(.system(size: 26))
                    .foregroundColor(daemon != nil ? .green : .accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("helper.sheet_title"))
                        .font(.headline)
                    Text(L10n.t("helper.sheet_subtitle"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            CardContainer(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    statusRow(
                        L10n.t("helper.status_label"),
                        value: daemon != nil
                            ? L10n.t("helper.status_running", daemon!.pid, daemon!.euid)
                            : L10n.t("helper.status_stopped"),
                        ok: daemon != nil
                    )
                    statusRow(L10n.t("helper.label_label"), value: PrivilegedHelperConstants.daemonLabel, ok: nil)
                    statusRow(L10n.t("helper.binary_label"), value: PrivilegedHelperConstants.helperInstallPath, ok: nil)
                    statusRow(L10n.t("helper.plist_label"), value: PrivilegedHelperConstants.plistPath, ok: nil)
                    if let d = daemon {
                        statusRow(
                            L10n.t("helper.fda_label"),
                            value: d.daemonFullDiskAccess.displayName,
                            ok: d.daemonFullDiskAccess == .granted
                        )
                    }
                }
            }

            if let d = daemon, d.daemonFullDiskAccess == .denied {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(L10n.t("helper.fda_hint"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 8) {
                    AsrActionButton(L10n.t("banner.open_fda_settings"), systemImage: "gearshape", kind: .secondary) {
                        appState.openFullDiskAccessSettings()
                    }
                    AsrActionButton(L10n.t("banner.reveal_helper"), systemImage: "folder", kind: .secondary) {
                        appState.revealHelperBinaryInFinder()
                    }
                }
            }

            Text(L10n.t("helper.security_note"))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                if daemon != nil {
                    AsrActionButton(
                        appState.isUpdatingHelperDaemon ? L10n.t("helper.uninstalling") : L10n.t("helper.uninstall_btn"),
                        systemImage: "trash",
                        kind: .destructive,
                        disabled: appState.isUpdatingHelperDaemon
                    ) {
                        appState.uninstallPrivilegedHelper()
                    }
                }

                Spacer()

                AsrActionButton(L10n.t("common.close"), kind: .secondary) {
                    appState.showHelperManageSheet = false
                }

                AsrActionButton(
                    appState.isUpdatingHelperDaemon
                        ? L10n.t("helper.working")
                        : (daemon != nil ? L10n.t("helper.reinstall_btn") : L10n.t("helper.install_btn")),
                    systemImage: "checkmark.shield",
                    kind: .primary,
                    disabled: appState.isUpdatingHelperDaemon
                ) {
                    appState.installPrivilegedHelper()
                }
            }
        }
        .padding(20)
        .frame(width: 550)
    }

    private func statusRow(_ label: String, value: String, ok: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 118, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(ok == true ? .green : (ok == false ? .orange : Color(NSColor.labelColor)))
                .lineLimit(1)
            Spacer()
        }
    }
}
