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
                    // 1. Appearance Mode Card (Follow System / Light / Dark)
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: appState.appearance.systemImage)
                                    .font(.system(size: 16))
                                    .foregroundColor(.accentColor)
                                Text(L10n.t("settings.appearance_section"))
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                StatusPill(
                                    text: appState.appearance.localizedTitle,
                                    color: .accentColor
                                )
                            }

                            Text(L10n.t("settings.appearance_desc"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            HStack(spacing: 10) {
                                ForEach(AppAppearance.allCases) { mode in
                                    appearanceChoiceButton(mode, isSelected: appState.appearance == mode)
                                }
                            }
                        }
                    }

                    // 2. Language Switcher Card (Compact Dropdown)
                    CardContainer(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Image(systemName: "globe")
                                    .font(.system(size: 16))
                                    .foregroundColor(.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.t("settings.lang_section"))
                                        .font(.system(size: 14, weight: .bold))
                                    Text(L10n.t("settings.lang_current_effective", effectiveLang.nativeDisplayName))
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()

                                Menu {
                                    ForEach(AppLanguage.allCases) { lang in
                                        Button(action: {
                                            appState.language = lang
                                        }) {
                                            if currentLang == lang {
                                                Label("[\(lang.flagOrCode)] \(lang.nativeDisplayName)", systemImage: "checkmark")
                                            } else {
                                                Text("[\(lang.flagOrCode)] \(lang.nativeDisplayName)")
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(currentLang.flagOrCode)
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.14))
                                            .cornerRadius(4)
                                        Text(currentLang.nativeDisplayName)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundColor(Color(NSColor.labelColor))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(NSColor.windowBackgroundColor))
                                    .cornerRadius(8)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(Color(NSColor.separatorColor).opacity(0.75), lineWidth: 1)
                                    )
                                }
                                .menuStyle(BorderlessButtonMenuStyle())
                                .fixedSize()
                            }

                            Text(L10n.t("settings.lang_desc"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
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

                    // 5. System Command Availability Check (All 10 native macOS tools)
                    CardContainer(padding: 16) {
                        let tools = appState.permissionReport.toolChecks
                        let allOK = appState.permissionReport.allToolsAvailable
                        let availCount = appState.permissionReport.availableToolCount
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "terminal.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(allOK ? .green : .orange)
                                Text(L10n.t("settings.tools_section"))
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                StatusPill(
                                    text: allOK
                                        ? L10n.t("settings.tools_all_ok", availCount, tools.count)
                                        : L10n.t("settings.tools_partial", availCount, tools.count),
                                    color: allOK ? .green : .orange
                                )
                            }

                            Text(L10n.t("settings.tools_desc"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)

                            let rows = stride(from: 0, to: tools.count, by: 2).map { i in
                                Array(tools[i..<min(i + 2, tools.count)])
                            }
                            VStack(spacing: 8) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { _, pair in
                                    HStack(spacing: 8) {
                                        ForEach(pair) { tool in
                                            toolCheckRow(tool)
                                        }
                                        if pair.count == 1 {
                                            Spacer().frame(maxWidth: .infinity)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 6. About AsrCloner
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
                                Text(L10n.t("settings.license_row"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 150, alignment: .leading)
                                StatusPill(text: L10n.t("settings.license_value"), color: .green)
                                Spacer()
                            }

                            HStack {
                                Text(L10n.t("settings.github_row"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 150, alignment: .leading)
                                Button(action: {
                                    if let url = URL(string: "https://github.com/vfishv/AsrCloner") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }) {
                                    Text("https://github.com/vfishv/AsrCloner")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundColor(.accentColor)
                                        .underline()
                                }
                                .buttonStyle(PlainButtonStyle())
                                Spacer()
                                AsrActionButton(L10n.t("settings.open_github"), systemImage: "safari", kind: .secondary) {
                                    if let url = URL(string: "https://github.com/vfishv/AsrCloner") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                            }

                            Divider()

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

    private func appearanceChoiceButton(_ mode: AppAppearance, isSelected: Bool) -> some View {
        Button(action: {
            appState.appearance = mode
        }) {
            HStack(spacing: 8) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(isSelected ? .white : .accentColor)

                Text(mode.localizedTitle)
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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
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

    private func toolCheckRow(_ tool: SystemToolCheck) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tool.available ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(tool.available ? .green : (tool.required ? .red : .orange))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tool.path)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(tool.available ? L10n.t("settings.tool_supported") : L10n.t("settings.tool_missing"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tool.available ? .green : (tool.required ? .red : .orange))
                }
                Text(tool.localizedPurpose)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.windowBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    tool.available
                        ? Color(NSColor.separatorColor).opacity(0.45)
                        : (tool.required ? Color.red.opacity(0.5) : Color.orange.opacity(0.5)),
                    lineWidth: 1
                )
        )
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
