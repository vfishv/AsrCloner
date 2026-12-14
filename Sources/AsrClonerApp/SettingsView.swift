import SwiftUI
import AppKit
import AsrClonerCore

struct SettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        // Touch appState.language so SwiftUI refreshes immediately on language switch
        let currentLang = appState.language
        let effectiveLang = currentLang.resolved

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.title"))
                        .font(.system(size: 16, weight: .bold))
                    Text(L10n.t("settings.subtitle"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 1. Language Switcher Card
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "globe")
                                    .font(.system(size: 16))
                                    .foregroundColor(.accentColor)
                                Text(L10n.t("settings.lang_section"))
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                StatusPill(
                                    text: L10n.t("settings.lang_current_effective", effectiveLang.nativeDisplayName),
                                    color: .accentColor
                                )
                            }

                            Text(L10n.t("settings.lang_desc"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            // Clean macOS 11+ compatible 2x5 language selector grid (10 languages + Follow System)
                            VStack(spacing: 8) {
                                languageChoiceButton(.system, isSelected: currentLang == .system)
                                HStack(spacing: 8) {
                                    languageChoiceButton(.en, isSelected: currentLang == .en)
                                    languageChoiceButton(.zh, isSelected: currentLang == .zh)
                                }
                                HStack(spacing: 8) {
                                    languageChoiceButton(.zhHant, isSelected: currentLang == .zhHant)
                                    languageChoiceButton(.ja, isSelected: currentLang == .ja)
                                }
                                HStack(spacing: 8) {
                                    languageChoiceButton(.ko, isSelected: currentLang == .ko)
                                    languageChoiceButton(.de, isSelected: currentLang == .de)
                                }
                                HStack(spacing: 8) {
                                    languageChoiceButton(.fr, isSelected: currentLang == .fr)
                                    languageChoiceButton(.es, isSelected: currentLang == .es)
                                }
                                HStack(spacing: 8) {
                                    languageChoiceButton(.it, isSelected: currentLang == .it)
                                    languageChoiceButton(.nl, isSelected: currentLang == .nl)
                                }
                            }
                        }
                    }

                    // 2. Menu Bar & Window Behavior
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "menubar.rectangle")
                                    .font(.system(size: 16))
                                    .foregroundColor(.blue)
                                Text(L10n.t("settings.menubar_section"))
                                    .font(.system(size: 14, weight: .bold))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(L10n.t("settings.keep_menubar"), isOn: $appState.keepInMenuBarOnClose)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(L10n.t("settings.keep_menubar_desc"))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 20)
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(L10n.t("settings.hide_dock"), isOn: $appState.hideDockIconWhenClosed)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .disabled(!appState.keepInMenuBarOnClose)
                                Text(L10n.t("settings.hide_dock_desc"))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 20)
                            }
                        }
                    }

                    // 3. Permissions & Root Privileged Helper
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(.green)
                                Text(L10n.t("settings.permissions_section"))
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                AsrActionButton(L10n.t("common.refresh"), systemImage: "arrow.clockwise", kind: .secondary) {
                                    appState.refreshPermissions()
                                    appState.refreshHelperDaemonStatus()
                                }
                            }

                            // Full Disk Access Row
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.t("settings.fda_row"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(appState.permissionReport.fullDiskAccess.displayName)
                                        .font(.system(size: 11))
                                        .foregroundColor(appState.permissionReport.fullDiskAccess == .granted ? .green : .orange)
                                }
                                Spacer()
                                AsrActionButton(L10n.t("banner.open_fda_settings"), systemImage: "gearshape", kind: .secondary) {
                                    appState.openFullDiskAccessSettings()
                                }
                                AsrActionButton(L10n.t("banner.reveal_app"), systemImage: "folder", kind: .secondary) {
                                    appState.revealAppInFinder()
                                }
                            }

                            Divider()

                            // Root Helper Daemon Row
                            HStack {
                                let daemon = appState.helperDaemonStatus
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.t("settings.helper_row"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(
                                        daemon != nil
                                            ? L10n.t("helper.status_running", daemon!.pid, daemon!.euid)
                                            : L10n.t("helper.status_stopped")
                                    )
                                    .font(.system(size: 11))
                                    .foregroundColor(daemon != nil ? .green : .secondary)
                                }
                                Spacer()
                                AsrActionButton(
                                    daemon != nil ? L10n.t("sidebar.helper_manage") : L10n.t("editor.helper_auth_btn"),
                                    systemImage: "key.fill",
                                    kind: daemon != nil ? .secondary : .primary
                                ) {
                                    appState.showHelperManageSheet = true
                                }
                            }

                            Divider()

                            // Power Status Row
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.t("settings.power_row"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(appState.permissionReport.powerStatus.summaryText)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                StatusPill(text: L10n.t("editor.sleep_ready"), color: .blue)
                            }
                        }
                    }

                    // 4. About AsrCloner
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "info.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(.secondary)
                                Text(L10n.t("settings.about_section"))
                                    .font(.system(size: 14, weight: .bold))
                            }

                            infoRow(L10n.t("settings.version_row"), value: "AsrCloner v\(AsrClonerVersion.current)")
                            infoRow(L10n.t("settings.compat_row"), value: L10n.t("settings.compat_value"))

                            HStack {
                                Text(L10n.t("settings.data_dir_row"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 150, alignment: .leading)
                                Text(appState.dataDirectoryURL.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                AsrActionButton(L10n.t("settings.reveal_data_dir"), systemImage: "folder", kind: .secondary) {
                                    NSWorkspace.shared.open(appState.dataDirectoryURL)
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
    }

    private func languageChoiceButton(_ lang: AppLanguage, isSelected: Bool) -> some View {
        Button(action: {
            appState.language = lang
        }) {
            HStack(spacing: 8) {
                Text(lang.flagOrCode)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(isSelected ? .white : .accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(isSelected ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.12))
                    .cornerRadius(4)

                Text(lang.nativeDisplayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : Color(NSColor.labelColor))
                    .lineLimit(1)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(isSelected ? Color.accentColor : Color(NSColor.windowBackgroundColor))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color(NSColor.separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 150, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
            Spacer()
        }
    }
}
