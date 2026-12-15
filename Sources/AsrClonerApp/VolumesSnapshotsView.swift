import SwiftUI
import AsrClonerCore

struct VolumesSnapshotsView: View {
    @ObservedObject var appState: AppState
    @State private var pendingDeleteSnapshot: (volume: CloneVolume, snapshot: APFSSnapshotInfo)?

    var body: some View {
        let _ = appState.language
        HSplitView {
            // Left: Volume list grouped by APFS container
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.t("volumes.title"))
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    AsrActionButton(L10n.t("format.open_btn"), systemImage: "externaldrive.badge.plus", kind: .secondary) {
                        appState.showDriveSetupSheet = true
                    }
                    AsrActionButton(L10n.t("common.refresh"), systemImage: "arrow.clockwise", kind: .secondary, disabled: appState.isRefreshingDisks) {
                        appState.refreshDisks()
                    }
                }
                .padding(12)
                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(appState.containers) { container in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(container.containerReference)
                                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(L10n.t(
                                        "volumes.free_of",
                                        ByteFormatter.string(fromBytes: container.capacityFree),
                                        ByteFormatter.string(fromBytes: container.capacityCeiling)
                                    ))
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 6)

                                ForEach(container.volumes) { vol in
                                    let selected = appState.inspectedVolume?.id == vol.id
                                    Button(action: {
                                        appState.inspectVolume(vol)
                                    }) {
                                        HStack(spacing: 10) {
                                            Image(systemName: vol.isInternal ? "internaldrive" : "externaldrive")
                                                .font(.system(size: 16))
                                                .foregroundColor(vol.isCurrentBootVolume ? .green : .accentColor)
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(vol.name)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundColor(Color(NSColor.labelColor))
                                                    if vol.isCurrentBootVolume {
                                                        StatusPill(text: L10n.t("vol.boot_pill"), color: .green)
                                                    }
                                                }
                                                Text("\(vol.deviceIdentifier) · \(L10n.t("vol.used", ByteFormatter.string(fromBytes: vol.usedBytes)))")
                                                    .font(.system(size: 11))
                                                    .foregroundColor(.secondary)
                                            }
                                            Spacer()
                                        }
                                        .padding(8)
                                        .background(selected ? Color.accentColor.opacity(0.15) : Color.clear)
                                        .cornerRadius(7)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
            .frame(minWidth: 250, idealWidth: 290, maxWidth: 340)

            // Right: Volume Detail, Bootability Check & APFS Snapshots
            ScrollView {
                if let vol = appState.inspectedVolume {
                    VStack(alignment: .leading, spacing: 14) {
                        CardContainer {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: vol.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(vol.name)
                                            .font(.title3)
                                            .fontWeight(.bold)
                                        Text(vol.displaySubtitle)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if vol.isCurrentBootVolume {
                                        AsrActionButton(L10n.t("editor.create_local_snap"), systemImage: "camera", kind: .primary) {
                                            appState.createLocalSnapshot()
                                        }
                                    }
                                }

                                CapacityUsageBar(usedBytes: vol.usedBytes, capacityBytes: vol.capacityBytes, tint: .accentColor)

                                HStack(spacing: 20) {
                                    detailMetric(label: L10n.t("volumes.metric_device"), value: vol.deviceNode)
                                    detailMetric(label: L10n.t("volumes.metric_mount"), value: vol.mountPoint ?? L10n.t("vol.unmounted"))
                                    detailMetric(label: L10n.t("volumes.metric_used"), value: ByteFormatter.string(fromBytes: vol.usedBytes))
                                    detailMetric(label: L10n.t("volumes.metric_free"), value: ByteFormatter.string(fromBytes: vol.freeBytes))
                                }

                                if let dataDev = vol.pairedDataDeviceIdentifier, let dataName = vol.pairedDataVolumeName {
                                    Text(L10n.t("vol.paired_data", dataName, dataDev))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }

                        if let boot = appState.inspectedBootReport {
                            CardContainer {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Image(systemName: boot.isBootableStructure ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                            .foregroundColor(boot.isBootableStructure ? .green : .orange)
                                        Text(L10n.t("volumes.boot_title"))
                                            .font(.system(size: 13.5, weight: .semibold))
                                        Spacer()
                                        StatusPill(
                                            text: boot.isBootableStructure ? L10n.t("volumes.boot_ok") : L10n.t("volumes.boot_incomplete"),
                                            color: boot.isBootableStructure ? .green : .orange
                                        )
                                    }

                                    HStack(spacing: 14) {
                                        checkChip("APFS", ok: boot.isAPFS)
                                        checkChip(L10n.t("volumes.chip_system"), ok: boot.hasSystemRole)
                                        checkChip(L10n.t("volumes.chip_data"), ok: boot.hasPairedDataVolume)
                                        checkChip("Preboot", ok: boot.hasPrebootVolume)
                                        checkChip("Recovery", ok: boot.hasRecoveryVolume)
                                    }

                                    ForEach(boot.notes, id: \.self) { note in
                                        Text("• \(note)")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }

                        CardContainer {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: "camera.on.rectangle")
                                        .foregroundColor(.blue)
                                    Text(L10n.t("volumes.snap_list_title", appState.inspectedSnapshots.count))
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Spacer()
                                    if appState.isInspectingVolume {
                                        ProgressView()
                                            .scaleEffect(0.6)
                                    }
                                }

                                if appState.inspectedSnapshots.isEmpty {
                                    Text(L10n.t("volumes.snap_empty"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .padding(.vertical, 8)
                                } else {
                                    ForEach(appState.inspectedSnapshots) { snap in
                                        HStack(alignment: .top) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(snap.name)
                                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                Text("UUID: \(snap.uuid) · XID: \(snap.xid)")
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundColor(.secondary)
                                            }
                                            Spacer()
                                            HStack(spacing: 6) {
                                                if snap.isSystemOSUpdateSnapshot {
                                                    StatusPill(text: L10n.t("volumes.snap_ssv"), color: .blue)
                                                }
                                                if snap.isTimeMachineLocalSnapshot {
                                                    StatusPill(text: L10n.t("volumes.snap_local"), color: .green)
                                                }

                                                let isMounted = appState.mountedSnapshotPaths[snap.id] != nil
                                                let isBusy = appState.isMountingSnapshotID == snap.id

                                                if isMounted {
                                                    StatusPill(text: L10n.t("volumes.snap_mounted_pill"), color: .purple)
                                                    AsrActionButton(L10n.t("volumes.snap_open_finder"), systemImage: "folder", kind: .secondary, disabled: isBusy) {
                                                        appState.mountSnapshotAndOpenInFinder(volume: vol, snapshot: snap)
                                                    }
                                                    AsrActionButton(L10n.t("volumes.snap_unmount"), systemImage: "eject", kind: .secondary, disabled: isBusy) {
                                                        appState.unmountSnapshot(snap)
                                                    }
                                                } else {
                                                    AsrActionButton(L10n.t("volumes.snap_browse"), systemImage: "eye", kind: .secondary, disabled: isBusy) {
                                                        appState.mountSnapshotAndOpenInFinder(volume: vol, snapshot: snap)
                                                    }
                                                    .help(L10n.t("volumes.snap_browse_help"))
                                                }

                                                Button(action: {
                                                    appState.copyToClipboard(snap.name)
                                                }) {
                                                    Image(systemName: "doc.on.doc")
                                                        .font(.system(size: 11))
                                                }
                                                .buttonStyle(PlainButtonStyle())
                                                .help(L10n.t("volumes.snap_copy_help"))

                                                if !snap.isSystemOSUpdateSnapshot {
                                                    Button(action: {
                                                        pendingDeleteSnapshot = (vol, snap)
                                                    }) {
                                                        Image(systemName: "trash")
                                                            .font(.system(size: 11))
                                                            .foregroundColor(.red)
                                                    }
                                                    .buttonStyle(PlainButtonStyle())
                                                    .help(appState.helperDaemonStatus != nil
                                                        ? L10n.t("volumes.snap_delete_daemon_help")
                                                        : L10n.t("volumes.snap_delete_auth_help"))
                                                }
                                            }
                                        }
                                        .padding(.vertical, 6)
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                } else {
                    Text(L10n.t("volumes.select_hint"))
                        .foregroundColor(.secondary)
                        .padding(32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert(isPresented: Binding(
            get: { pendingDeleteSnapshot != nil },
            set: { if !$0 { pendingDeleteSnapshot = nil } }
        )) {
            let item = pendingDeleteSnapshot
            return Alert(
                title: Text(L10n.t("volumes.delete_confirm_title")),
                message: Text(L10n.t("volumes.delete_confirm_msg", item?.volume.name ?? "", item?.snapshot.name ?? "")),
                primaryButton: .destructive(Text(L10n.t("volumes.delete_confirm_btn"))) {
                    if let target = item {
                        appState.deleteSnapshot(volume: target.volume, snapshot: target.snapshot)
                    }
                    pendingDeleteSnapshot = nil
                },
                secondaryButton: .cancel(Text(L10n.t("common.cancel"))) {
                    pendingDeleteSnapshot = nil
                }
            )
        }
    }

    private func detailMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
    }

    private func checkChip(_ title: String, ok: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundColor(ok ? .green : .secondary)
                .font(.system(size: 11))
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(NSColor.windowBackgroundColor))
        .cornerRadius(6)
    }
}
