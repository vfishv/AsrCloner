import SwiftUI
import AppKit
import AsrClonerCore

/// Guided 3-step assistant for safely initializing a new external physical drive as GPT + APFS.
/// Internal drives and the active macOS boot disk are never shown and are hard-blocked in Core & Helper.
struct DriveSetupAssistantSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.presentationMode) private var presentationMode

    @State private var selectedDiskID: String = ""
    @State private var volumeName: String = "AsrBackup"
    @State private var filesystem: DiskFormatFilesystem = .apfs
    @State private var enableEncryption: Bool = false
    @State private var passphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var confirmText: String = ""
    @State private var errorMessage: String?
    @State private var successVolumeName: String?
    @State private var successDiskID: String?

    private var selectedDisk: ExternalDiskCandidate? {
        appState.externalDiskCandidates.first { $0.deviceIdentifier == selectedDiskID }
            ?? appState.externalDiskCandidates.first
    }

    private var cleanVolumeName: String {
        volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var passwordValid: Bool {
        if !enableEncryption { return true }
        return !passphrase.isEmpty && passphrase == confirmPassphrase
    }

    private var canFormat: Bool {
        guard let disk = selectedDisk else { return false }
        guard !appState.isFormattingDisk else { return false }
        guard !cleanVolumeName.isEmpty, cleanVolumeName.count <= 64,
              !cleanVolumeName.contains("/"), !cleanVolumeName.contains(":") else { return false }
        guard passwordValid else { return false }
        return confirmText == "FORMAT" || confirmText == disk.deviceIdentifier
    }

    var body: some View {
        let _ = appState.language
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.plus")
                    .font(.system(size: 24))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("format.title"))
                        .font(.headline)
                    Text(L10n.t("format.subtitle"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                AsrActionButton(
                    L10n.t("common.refresh"),
                    systemImage: "arrow.clockwise",
                    kind: .secondary,
                    disabled: appState.isLoadingExternalDisks || appState.isFormattingDisk
                ) {
                    appState.refreshExternalDisks()
                }
            }

            Divider()

            if let doneName = successVolumeName, let doneDisk = successDiskID {
                successView(diskID: doneDisk, newVolumeName: doneName)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // Safety Notice Banner
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundColor(.green)
                            Text(L10n.t("format.internal_protected_note"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.08))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.green.opacity(0.35), lineWidth: 1)
                        )

                        // Step 1: Select External Physical Drive
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("format.step1_disk"))
                                .font(.system(size: 13, weight: .bold))

                            if appState.isLoadingExternalDisks {
                                HStack(spacing: 8) {
                                    ProgressView().scaleEffect(0.7)
                                    Text(L10n.t("common.refresh"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 8)
                            } else if appState.externalDiskCandidates.isEmpty {
                                Text(L10n.t("format.no_external"))
                                    .font(.system(size: 12))
                                    .foregroundColor(.orange)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.orange.opacity(0.08))
                                    .cornerRadius(8)
                            } else {
                                VStack(spacing: 6) {
                                    ForEach(appState.externalDiskCandidates) { disk in
                                        let isSel = (selectedDisk?.id == disk.id)
                                        Button(action: {
                                            selectedDiskID = disk.deviceIdentifier
                                            confirmText = ""
                                        }) {
                                            HStack(spacing: 10) {
                                                Image(systemName: "externaldrive.fill")
                                                    .font(.system(size: 18))
                                                    .foregroundColor(isSel ? .white : .orange)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(disk.mediaName)
                                                            .font(.system(size: 13, weight: .semibold))
                                                            .foregroundColor(isSel ? .white : Color(NSColor.labelColor))
                                                        Text(disk.deviceNode)
                                                            .font(.system(size: 11, design: .monospaced))
                                                            .foregroundColor(isSel ? .white.opacity(0.85) : .secondary)
                                                    }
                                                    let volsText = disk.existingVolumeNames.isEmpty
                                                        ? disk.partitionScheme
                                                        : "\(disk.partitionScheme) · \(disk.existingVolumeNames.joined(separator: ", "))"
                                                    Text("\(disk.busProtocol) · \(ByteFormatter.string(fromBytes: disk.sizeBytes)) · \(volsText)")
                                                        .font(.system(size: 11))
                                                        .foregroundColor(isSel ? .white.opacity(0.85) : .secondary)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                                if isSel {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundColor(.white)
                                                }
                                            }
                                            .padding(10)
                                            .background(isSel ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                                            .cornerRadius(8)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .stroke(isSel ? Color.accentColor : Color(NSColor.separatorColor).opacity(0.6), lineWidth: 1)
                                            )
                                        }
                                        .buttonStyle(PlainButtonStyle())
                                    }
                                }
                            }
                        }

                        // Step 2: Volume Name, APFS Format & Optional FileVault Encryption
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L10n.t("format.step2_config"))
                                .font(.system(size: 13, weight: .bold))

                            HStack(spacing: 12) {
                                Text(L10n.t("format.vol_name_label"))
                                    .font(.system(size: 12))
                                    .frame(width: 110, alignment: .leading)
                                TextField(L10n.t("format.vol_name_placeholder"), text: $volumeName)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                            }

                            HStack(spacing: 12) {
                                Text(L10n.t("format.fs_label"))
                                    .font(.system(size: 12))
                                    .frame(width: 110, alignment: .leading)
                                Picker("", selection: $filesystem) {
                                    ForEach(DiskFormatFilesystem.allCases) { fs in
                                        Text(fs.localizedTitle).tag(fs)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            Toggle(L10n.t("format.encrypt_toggle"), isOn: $enableEncryption)
                                .font(.system(size: 12))

                            if enableEncryption {
                                HStack(spacing: 10) {
                                    SecureField(L10n.t("format.pass_placeholder"), text: $passphrase)
                                        .textFieldStyle(RoundedBorderTextFieldStyle())
                                    SecureField(L10n.t("format.pass_confirm_placeholder"), text: $confirmPassphrase)
                                        .textFieldStyle(RoundedBorderTextFieldStyle())
                                }
                                if !passwordValid {
                                    Text(L10n.t("format.pass_mismatch"))
                                        .font(.caption)
                                        .foregroundColor(.red)
                                }
                            }
                        }

                        // Step 3: Transparent Command Preview & Mandatory Confirmation
                        if let disk = selectedDisk {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.t("format.step3_confirm"))
                                    .font(.system(size: 13, weight: .bold))

                                let cmds = DiskFormatService.previewCommands(
                                    diskIdentifier: disk.deviceIdentifier,
                                    volumeName: cleanVolumeName.isEmpty ? "AsrBackup" : cleanVolumeName,
                                    filesystem: filesystem,
                                    enableEncryption: enableEncryption
                                )
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L10n.t("format.cmd_preview"))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.secondary)
                                    Text(cmds.joined(separator: " && "))
                                        .font(.system(size: 11, design: .monospaced))
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color(NSColor.textBackgroundColor))
                                        .cornerRadius(6)
                                }

                                Text(L10n.t("format.confirm_prompt", disk.displayTitle, disk.deviceIdentifier))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.red)

                                TextField(L10n.t("format.confirm_placeholder", disk.deviceIdentifier), text: $confirmText)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                            }
                        }

                        if let err = errorMessage {
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundColor(.red)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08))
                                .cornerRadius(6)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 420)
            }

            Divider()

            HStack {
                if appState.isFormattingDisk {
                    ProgressView().scaleEffect(0.7)
                    Text(L10n.t("format.running"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                AsrActionButton(L10n.t("common.close"), kind: .secondary, disabled: appState.isFormattingDisk) {
                    appState.showDriveSetupSheet = false
                    presentationMode.wrappedValue.dismiss()
                }
                if successVolumeName == nil {
                    AsrActionButton(
                        L10n.t("format.run_btn"),
                        systemImage: "flame.fill",
                        kind: .destructive,
                        disabled: !canFormat
                    ) {
                        guard let disk = selectedDisk else { return }
                        errorMessage = nil
                        let targetName = cleanVolumeName
                        appState.formatExternalDisk(
                            disk: disk,
                            volumeName: targetName,
                            filesystem: filesystem,
                            passphrase: enableEncryption ? passphrase : nil
                        ) { result in
                            switch result {
                            case .success:
                                successDiskID = disk.deviceNode
                                successVolumeName = targetName
                                confirmText = ""
                                passphrase = ""
                                confirmPassphrase = ""
                            case let .failure(err):
                                errorMessage = err.localizedDescription
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            appState.refreshExternalDisks()
        }
    }

    private func successView(diskID: String, newVolumeName: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("format.success_title"))
                        .font(.system(size: 15, weight: .bold))
                    Text(L10n.t("format.success_body", diskID, newVolumeName))
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                }
            }

            HStack {
                AsrActionButton(L10n.t("format.use_as_target"), systemImage: "externaldrive.badge.checkmark", kind: .primary) {
                    let mountPath = "/Volumes/\(newVolumeName)"
                    appState.updateSelectedTask {
                        $0.targetRef = mountPath
                        $0.targetDisplayName = newVolumeName
                    }
                    appState.activeTab = .tasks
                    appState.showDriveSetupSheet = false
                    presentationMode.wrappedValue.dismiss()
                }
                Spacer()
            }
        }
        .padding(14)
        .background(Color.green.opacity(0.08))
        .cornerRadius(10)
    }
}
