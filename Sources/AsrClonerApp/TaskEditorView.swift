import SwiftUI
import AppKit
import AsrClonerCore

struct TaskEditorView: View {
    @ObservedObject var appState: AppState
    @State private var showAdvancedOptions = false
    @State private var confirmEraseInput = ""
    @State private var copiedBanner = false

    var body: some View {
        let _ = appState.language // Observe language changes for live re-render
        if let task = appState.selectedTask {
            VStack(spacing: 0) {
                headerBar(task: task)
                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let notice = appState.reattachedNotice {
                            reattachedNoticeBanner(text: notice)
                        }

                        if let interrupted = appState.interruptedJobRecord {
                            interruptedJobBanner(record: interrupted)
                        }

                        if appState.permissionReport.fullDiskAccess != .granted {
                            fullDiskAccessBanner
                        }

                        if appState.helperDaemonStatus == nil && appState.showHelperSetupBanner {
                            rootHelperSetupBanner
                        } else if let daemon = appState.helperDaemonStatus, daemon.daemonFullDiskAccess == .denied {
                            daemonFDABanner
                        }

                        sourceModeTargetRow(task: task)

                        if task.mode == .snapshotRestore || task.mode == .snapshotDelta {
                            snapshotConfigCard(task: task)
                        }

                        if let report = appState.preflightReport {
                            preflightCard(report: report)
                        }

                        advancedAndScheduleCard(task: task)

                        if let report = appState.preflightReport {
                            commandPreviewCard(commands: report.plannedCommands)
                        }

                        if appState.isRunning || !appState.liveLogs.isEmpty {
                            liveProgressCard
                        }
                    }
                    .padding(18)
                }

                Divider()
                bottomActionBar(task: task)
            }
            .sheet(isPresented: $appState.showEraseConfirmSheet) {
                eraseConfirmationSheet(task: task)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "arrow.2.squarepath")
                    .font(.system(size: 36))
                    .foregroundColor(.secondary)
                Text(L10n.t("editor.no_task"))
                    .font(.headline)
                AsrActionButton(L10n.t("editor.new_task"), systemImage: "plus", kind: .primary) {
                    appState.addNewTask()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Header

    private func headerBar(task: CloneTask) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.checkmark")
                .font(.system(size: 20))
                .foregroundColor(.accentColor)

            TextField(
                L10n.t("editor.task_name_placeholder"),
                text: Binding(
                    get: { task.name },
                    set: { newVal in appState.updateSelectedTask { $0.name = newVal } }
                )
            )
            .textFieldStyle(PlainTextFieldStyle())
            .font(.system(size: 16, weight: .bold))

            Spacer()

            if let last = task.lastRunDate {
                Text(L10n.t("editor.last_run", Self.dateFormatter.string(from: last)))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            AsrActionButton(L10n.t("editor.refresh_disks"), systemImage: "arrow.clockwise", kind: .secondary, disabled: appState.isRefreshingDisks) {
                appState.refreshDisks()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - 3-Card Clone Workflow

    private func sourceModeTargetRow(task: CloneTask) -> some View {
        HStack(alignment: .top, spacing: 12) {
            volumeCard(
                title: L10n.t("editor.source_title"),
                accent: .blue,
                selectedRef: task.sourceRef,
                placeholder: L10n.t("editor.source_placeholder"),
                isTarget: false,
                task: task
            )

            VStack {
                Spacer()
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(.accentColor)
                Spacer()
            }
            .frame(width: 26)

            CardContainer(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "cpu")
                            .foregroundColor(.purple)
                        Text(L10n.t("editor.mode_title"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)
                    }

                    Picker("", selection: Binding(
                        get: { task.mode },
                        set: { newMode in appState.updateSelectedTask { $0.mode = newMode } }
                    )) {
                        ForEach(CloneMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .labelsHidden()

                    Text(task.mode.summary)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        StatusPill(
                            text: task.mode.erasesTarget ? L10n.t("mode.erases_target") : L10n.t("mode.non_destructive"),
                            color: task.mode.erasesTarget ? .orange : .green
                        )
                        if task.mode != .dataSync {
                            StatusPill(text: "/usr/sbin/asr", color: .blue)
                        }
                    }
                }
            }
            .frame(minWidth: 210, maxWidth: 250, minHeight: 165)

            VStack {
                Spacer()
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(.accentColor)
                Spacer()
            }
            .frame(width: 26)

            volumeCard(
                title: L10n.t("editor.target_title"),
                accent: .orange,
                selectedRef: task.targetRef,
                placeholder: L10n.t("editor.target_placeholder"),
                isTarget: true,
                task: task
            )
        }
    }

    private func volumeCard(
        title: String,
        accent: Color,
        selectedRef: String,
        placeholder: String,
        isTarget: Bool,
        task: CloneTask
    ) -> some View {
        let matchedVol = resolveVolume(ref: selectedRef)
        let selectableVolumes = appState.volumes.filter { vol in
            if isTarget {
                return !vol.isCurrentBootVolume && !vol.isSpecialSystemRole
            }
            return !vol.isSpecialSystemRole
        }

        return CardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: matchedVol?.isInternal == false ? "externaldrive.fill" : "internaldrive.fill")
                        .foregroundColor(accent)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    if let vol = matchedVol {
                        if vol.isCurrentBootVolume {
                            StatusPill(text: L10n.t("vol.boot_pill"), color: .green)
                        } else if !vol.isInternal {
                            StatusPill(text: L10n.t("vol.external_pill"), color: .orange)
                        }
                    }
                }

                Menu {
                    if !isTarget {
                        Button(L10n.t("vol.current_boot_menu")) {
                            appState.updateSelectedTask {
                                $0.sourceRef = "/"
                                $0.sourceDisplayName = L10n.t("vol.current_boot")
                            }
                        }
                        Divider()
                    }

                    ForEach(selectableVolumes) { vol in
                        Button(action: {
                            appState.updateSelectedTask {
                                if isTarget {
                                    $0.targetRef = vol.preferredASRTargetPath
                                    $0.targetDisplayName = vol.name
                                } else {
                                    $0.sourceRef = vol.preferredASRSourcePath
                                    $0.sourceDisplayName = vol.name
                                }
                            }
                        }) {
                            Text("\(vol.name) (\(vol.deviceIdentifier)) · \(L10n.t("vol.used", ByteFormatter.string(fromBytes: vol.usedBytes)))")
                        }
                    }

                    if task.mode == .dataSync {
                        Divider()
                        Button(L10n.t("vol.choose_folder")) {
                            pickDirectory(isTarget: isTarget)
                        }
                    }

                    if isTarget {
                        Divider()
                        Button(L10n.t("format.open_btn")) {
                            appState.showDriveSetupSheet = true
                        }
                    }
                } label: {
                    HStack {
                        Text(matchedVol?.name ?? (selectedRef.isEmpty ? placeholder : selectedRef))
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(NSColor.windowBackgroundColor))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(NSColor.separatorColor).opacity(0.6), lineWidth: 1)
                    )
                }
                .menuStyle(BorderlessButtonMenuStyle())

                if let vol = matchedVol {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(vol.displaySubtitle)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)

                        CapacityUsageBar(usedBytes: vol.usedBytes, capacityBytes: vol.capacityBytes, tint: accent)

                        HStack {
                            Text(L10n.t("vol.used", ByteFormatter.string(fromBytes: vol.usedBytes)))
                            Spacer()
                            Text(L10n.t("vol.free", ByteFormatter.string(fromBytes: vol.freeBytes)))
                        }
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                    }
                } else {
                    Text(selectedRef.isEmpty ? L10n.t("vol.select_prompt") : L10n.t("vol.path_prefix", selectedRef))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 165)
    }

    // MARK: - Snapshot Configuration

    private func snapshotConfigCard(task: CloneTask) -> some View {
        CardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "camera.on.rectangle")
                        .foregroundColor(.blue)
                    Text(L10n.t("editor.snap_card_title"))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    AsrActionButton(L10n.t("editor.create_local_snap"), systemImage: "camera", kind: .secondary) {
                        appState.createLocalSnapshot()
                    }
                }

                if task.mode == .snapshotDelta {
                    HStack(spacing: 10) {
                        Text(L10n.t("editor.from_snap_label"))
                            .font(.system(size: 12))
                            .frame(width: 185, alignment: .leading)
                        TextField(L10n.t("editor.from_snap_placeholder"), text: Binding(
                            get: { task.options.fromSnapshot ?? "" },
                            set: { val in appState.updateSelectedTask { $0.options.fromSnapshot = val } }
                        ))
                        .textFieldStyle(RoundedBorderTextFieldStyle())

                        if !appState.sourceSnapshots.isEmpty {
                            Menu(L10n.t("editor.pick_from_source")) {
                                ForEach(appState.sourceSnapshots) { snap in
                                    Button(snap.name) {
                                        appState.updateSelectedTask { $0.options.fromSnapshot = snap.name }
                                    }
                                }
                            }
                            .frame(width: 110)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Text(L10n.t("editor.to_snap_label"))
                        .font(.system(size: 12))
                        .frame(width: 185, alignment: .leading)
                    TextField(L10n.t("editor.to_snap_placeholder"), text: Binding(
                        get: { task.options.toSnapshot ?? "" },
                        set: { val in appState.updateSelectedTask { $0.options.toSnapshot = val } }
                    ))
                    .textFieldStyle(RoundedBorderTextFieldStyle())

                    if !appState.sourceSnapshots.isEmpty {
                        Menu(L10n.t("editor.pick_from_source")) {
                            ForEach(appState.sourceSnapshots) { snap in
                                Button(snap.name) {
                                    appState.updateSelectedTask { $0.options.toSnapshot = snap.name }
                                }
                            }
                        }
                        .frame(width: 110)
                    }
                }
            }
        }
    }

    // MARK: - Preflight Safety Card

    private func preflightCard(report: PreflightReport) -> some View {
        let headerColor: Color = report.hasBlockers ? .red : (report.hasWarnings ? .orange : .green)
        let headerIcon = report.hasBlockers ? "xmark.octagon.fill" : (report.hasWarnings ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
        let headerText = report.hasBlockers
            ? L10n.t("editor.pf_blocked")
            : (report.hasWarnings ? L10n.t("editor.pf_warning") : L10n.t("editor.pf_ok"))

        return CardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: headerIcon)
                        .foregroundColor(headerColor)
                    Text(headerText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(headerColor)
                    Spacer()
                }

                ForEach(report.issues) { issue in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: icon(for: issue.severity))
                            .font(.system(size: 11.5))
                            .foregroundColor(color(for: issue.severity))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.title)
                                .font(.system(size: 12, weight: .semibold))
                            Text(issue.detail)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Advanced Options & Schedule

    private func advancedAndScheduleCard(task: CloneTask) -> some View {
        CardContainer(padding: 12) {
            DisclosureGroup(isExpanded: $showAdvancedOptions) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider().padding(.top, 6)

                    if task.mode != .dataSync {
                        Toggle(L10n.t("editor.opt_verify"), isOn: Binding(
                            get: { task.options.verifyChecksum },
                            set: { v in appState.updateSelectedTask { $0.options.verifyChecksum = v } }
                        ))
                        if task.options.verifyChecksum {
                            Toggle(L10n.t("editor.opt_sha256"), isOn: Binding(
                                get: { task.options.useSHA256 },
                                set: { v in appState.updateSelectedTask { $0.options.useSHA256 = v } }
                            ))
                            .padding(.leading, 18)
                        }
                        Toggle(L10n.t("editor.opt_replication"), isOn: Binding(
                            get: { task.options.useReplication },
                            set: { v in appState.updateSelectedTask { $0.options.useReplication = v } }
                        ))
                        if task.mode == .bootableFull {
                            Toggle(L10n.t("editor.opt_auto_snap"), isOn: Binding(
                                get: { task.options.autoCreateSnapshot },
                                set: { v in appState.updateSelectedTask { $0.options.autoCreateSnapshot = v } }
                            ))
                        }
                    } else {
                        Toggle(L10n.t("editor.opt_rsync_delete"), isOn: Binding(
                            get: { task.options.rsyncDeleteExtraneous },
                            set: { v in appState.updateSelectedTask { $0.options.rsyncDeleteExtraneous = v } }
                        ))
                    }

                    Toggle(L10n.t("editor.opt_prevent_sleep"), isOn: Binding(
                        get: { task.options.preventSleep },
                        set: { v in appState.updateSelectedTask { $0.options.preventSleep = v } }
                    ))

                    Toggle(L10n.t("editor.opt_ignore_fda"), isOn: Binding(
                        get: { task.options.ignoreFullDiskAccessCheck },
                        set: { v in appState.updateSelectedTask { $0.options.ignoreFullDiskAccessCheck = v } }
                    ))

                    Divider()

                    HStack(spacing: 10) {
                        Image(systemName: "power")
                            .foregroundColor(.accentColor)
                        Text(L10n.t("editor.post_action_label"))
                            .font(.system(size: 12, weight: .semibold))

                        Picker("", selection: Binding(
                            get: { task.options.postRunAction },
                            set: { action in appState.updateSelectedTask { $0.options.postRunAction = action } }
                        )) {
                            ForEach(PostRunAction.allCases) { act in
                                Text(act.displayName).tag(act)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                        Spacer()
                    }

                    Divider()

                    HStack(spacing: 10) {
                        Image(systemName: "calendar.badge.clock")
                            .foregroundColor(.accentColor)
                        Text(L10n.t("editor.schedule_label"))
                            .font(.system(size: 12, weight: .semibold))

                        Picker("", selection: Binding(
                            get: { task.schedule.frequency },
                            set: { freq in appState.updateSelectedTask { $0.schedule.frequency = freq } }
                        )) {
                            ForEach(ScheduleFrequency.allCases) { f in
                                Text(f.displayName).tag(f)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)

                        if task.schedule.frequency == .daily || task.schedule.frequency == .weekly {
                            Stepper(L10n.t("editor.hour_label", String(format: "%02d", task.schedule.hour)), value: Binding(
                                get: { task.schedule.hour },
                                set: { v in appState.updateSelectedTask { $0.schedule.hour = max(0, min(23, v)) } }
                            ), in: 0...23)
                            .frame(width: 96)
                            Stepper(L10n.t("editor.min_label", String(format: "%02d", task.schedule.minute)), value: Binding(
                                get: { task.schedule.minute },
                                set: { v in appState.updateSelectedTask { $0.schedule.minute = max(0, min(59, v)) } }
                            ), in: 0...59)
                            .frame(width: 96)
                        } else if task.schedule.frequency == .hourly {
                            Stepper(L10n.t("editor.min_only_label", String(format: "%02d", task.schedule.minute)), value: Binding(
                                get: { task.schedule.minute },
                                set: { v in appState.updateSelectedTask { $0.schedule.minute = max(0, min(59, v)) } }
                            ), in: 0...59)
                            .frame(width: 115)
                        }

                        Spacer()

                        AsrActionButton(L10n.t("editor.apply_schedule"), systemImage: "checkmark", kind: .secondary) {
                            appState.applyScheduleForSelectedTask()
                        }
                    }
                }
                .font(.system(size: 12))
            } label: {
                HStack {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundColor(.secondary)
                    Text(L10n.t("editor.advanced_title"))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if task.options.postRunAction != .none {
                        StatusPill(text: task.options.postRunAction.shortBadge, color: .purple)
                    }
                    Text(task.schedule.summaryText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Command Preview

    private func commandPreviewCard(commands: [String]) -> some View {
        let joined = commands.joined(separator: " && ")
        return CardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "terminal")
                        .foregroundColor(.green)
                    Text(L10n.t("editor.cmd_preview"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if copiedBanner {
                        Text(L10n.t("common.copied"))
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                    AsrActionButton(L10n.t("editor.copy_cmd"), systemImage: "doc.on.doc", kind: .secondary) {
                        appState.copyToClipboard(joined)
                        copiedBanner = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedBanner = false
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    Text(joined)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(Color(NSColor.labelColor))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(NSColor.separatorColor).opacity(0.5), lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Live Progress & Console

    private var liveProgressCard: some View {
        CardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("editor.progress_title", appState.currentProgress.phase.displayName))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if let pct = appState.currentProgress.percent {
                        Text("\(Int(pct.rounded()))%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.accentColor)
                    }
                }

                if let pct = appState.currentProgress.percent {
                    ProgressView(value: pct, total: 100.0)
                        .progressViewStyle(LinearProgressViewStyle())
                } else if appState.isRunning {
                    ProgressView()
                        .progressViewStyle(LinearProgressViewStyle())
                }

                Text(appState.currentProgress.message)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(appState.liveLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 150)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(NSColor.separatorColor).opacity(0.5), lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Banners

    private var fullDiskAccessBanner: some View {
        let isDenied = appState.permissionReport.fullDiskAccess == .denied
        let tint: Color = isDenied ? .red : .orange

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 20))
                    .foregroundColor(tint)

                VStack(alignment: .leading, spacing: 3) {
                    Text(isDenied ? L10n.t("banner.fda_denied_title") : L10n.t("banner.fda_unknown_title"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(tint)
                    Text(L10n.t("banner.fda_body"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                AsrActionButton(L10n.t("banner.open_fda_settings"), systemImage: "gearshape", kind: .primary) {
                    appState.openFullDiskAccessSettings()
                }
                AsrActionButton(L10n.t("banner.reveal_app"), systemImage: "folder", kind: .secondary) {
                    appState.revealAppInFinder()
                }
                AsrActionButton(L10n.t("banner.recheck"), systemImage: "arrow.clockwise", kind: .secondary) {
                    appState.refreshPermissions()
                }
            }
        }
        .padding(12)
        .background(tint.opacity(0.08))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(tint.opacity(0.45), lineWidth: 1)
        )
    }

    private func reattachedNoticeBanner(text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.system(size: 18))
                .foregroundColor(.green)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: { appState.reattachedNotice = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(12)
        .background(Color.green.opacity(0.10))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.green.opacity(0.45), lineWidth: 1)
        )
    }

    private func interruptedJobBanner(record: ActiveJobRecord) -> some View {
        let isRsync = record.job.mode == .dataSync
        let pctText = record.lastProgress.percent.map { L10n.t("banner.interrupted_pct", Int($0.rounded())) } ?? ""

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 19))
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("banner.interrupted_title", record.job.taskName, pctText))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.orange)
                    Text(isRsync ? L10n.t("banner.interrupted_rsync") : L10n.t("banner.interrupted_asr"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                AsrActionButton(
                    isRsync ? L10n.t("banner.resume_sync") : L10n.t("banner.restart_clone"),
                    systemImage: "arrow.clockwise",
                    kind: .primary,
                    disabled: appState.isRunning
                ) {
                    appState.resumeOrRestartInterruptedJob()
                }
                AsrActionButton(L10n.t("banner.dismiss"), kind: .secondary) {
                    appState.dismissInterruptedJob()
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.09))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }

    private var rootHelperSetupBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.accentColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("banner.helper_title"))
                        .font(.system(size: 13, weight: .bold))
                    Text(L10n.t("banner.helper_body"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                AsrActionButton(
                    appState.isUpdatingHelperDaemon ? L10n.t("banner.helper_installing") : L10n.t("editor.helper_auth_btn"),
                    systemImage: "checkmark.shield",
                    kind: .primary,
                    disabled: appState.isUpdatingHelperDaemon
                ) {
                    appState.installPrivilegedHelper()
                }
                AsrActionButton(L10n.t("banner.helper_later"), kind: .secondary) {
                    appState.showHelperSetupBanner = false
                }
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    private var daemonFDABanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("banner.daemon_fda_title"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.orange)
                    Text(L10n.t("banner.daemon_fda_body"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                AsrActionButton(L10n.t("banner.open_fda_settings"), systemImage: "gearshape", kind: .primary) {
                    appState.openFullDiskAccessSettings()
                }
                AsrActionButton(L10n.t("banner.reveal_helper"), systemImage: "folder", kind: .secondary) {
                    appState.revealHelperBinaryInFinder()
                }
                AsrActionButton(L10n.t("banner.recheck"), systemImage: "arrow.clockwise", kind: .secondary) {
                    appState.refreshHelperDaemonStatus()
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Bottom Bar

    private func bottomActionBar(task: CloneTask) -> some View {
        let power = appState.permissionReport.powerStatus
        let daemonReady = appState.helperDaemonStatus != nil
        return HStack(spacing: 12) {
            if daemonReady {
                Button(action: { appState.showHelperManageSheet = true }) {
                    Label(L10n.t("editor.helper_ready"), systemImage: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundColor(.green)
                }
                .buttonStyle(PlainButtonStyle())
                .help(L10n.t("editor.helper_ready_help"))
            } else if appState.helperPathAvailable != nil {
                AsrActionButton(
                    appState.isUpdatingHelperDaemon ? L10n.t("editor.helper_authorizing") : L10n.t("editor.helper_auth_btn"),
                    systemImage: "key.fill",
                    kind: .secondary,
                    disabled: appState.isUpdatingHelperDaemon
                ) {
                    appState.showHelperManageSheet = true
                }
            } else {
                Label(L10n.t("editor.helper_missing"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
            }

            if appState.isRunning && task.options.preventSleep {
                StatusPill(text: L10n.t("editor.sleep_active"), color: .blue)
            } else if power.hasBattery && !power.isOnACPower {
                StatusPill(text: power.summaryText, color: .orange)
            } else {
                Label(task.options.preventSleep ? L10n.t("editor.sleep_ready") : L10n.t("editor.sleep_off"), systemImage: "bolt.shield")
                    .font(.caption)
                    .foregroundColor(task.options.preventSleep ? .secondary : .orange)
            }

            Spacer()

            if appState.isRunning {
                if appState.isPaused {
                    AsrActionButton(L10n.t("editor.resume_task"), systemImage: "play.fill", kind: .primary) {
                        appState.resumeActiveClone()
                    }
                } else {
                    AsrActionButton(L10n.t("editor.pause_task"), systemImage: "pause.fill", kind: .secondary) {
                        appState.pauseActiveClone()
                    }
                }
                AsrActionButton(L10n.t("editor.stop_task"), systemImage: "stop.fill", kind: .destructive) {
                    appState.cancelActiveClone()
                }
            } else {
                AsrActionButton(
                    L10n.t("editor.dry_run"),
                    systemImage: "eye",
                    kind: .secondary,
                    disabled: appState.preflightReport?.hasBlockers == true
                ) {
                    appState.runDryRun()
                }

                AsrActionButton(
                    task.mode.erasesTarget
                        ? (daemonReady ? L10n.t("editor.start_clone") : L10n.t("editor.start_clone_auth"))
                        : L10n.t("editor.start_sync"),
                    systemImage: "play.fill",
                    kind: .primary,
                    disabled: appState.preflightReport?.hasBlockers == true
                ) {
                    confirmEraseInput = ""
                    appState.requestLiveClone()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Erase Confirmation Sheet

    private func eraseConfirmationSheet(task: CloneTask) -> some View {
        let targetName = resolveVolume(ref: task.targetRef)?.name ?? task.targetRef
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("erase.title"))
                        .font(.headline)
                    Text(L10n.t("erase.subtitle"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("erase.source", appState.preflightReport?.sourceDescription ?? task.sourceRef))
                Text(L10n.t("erase.target", appState.preflightReport?.targetDescription ?? task.targetRef))
                    .foregroundColor(.red)
                    .fontWeight(.semibold)
                Text(L10n.t("erase.mode", task.mode.title))
            }
            .font(.system(size: 12.5))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("erase.prompt", targetName))
                    .font(.system(size: 12))
                TextField(L10n.t("erase.placeholder", targetName), text: $confirmEraseInput)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
            }

            HStack {
                Spacer()
                AsrActionButton(L10n.t("common.cancel"), kind: .secondary) {
                    appState.showEraseConfirmSheet = false
                }
                AsrActionButton(
                    L10n.t("erase.confirm_btn"),
                    systemImage: "flame.fill",
                    kind: .destructive,
                    disabled: !(confirmEraseInput == "ERASE" || confirmEraseInput == targetName)
                ) {
                    appState.confirmAndRunLiveClone()
                }
            }
        }
        .padding(20)
        .frame(width: 470)
    }

    // MARK: - Helpers

    private func resolveVolume(ref: String) -> CloneVolume? {
        guard !ref.isEmpty else { return nil }
        if ref == "/" {
            return appState.volumes.first { $0.isCurrentBootVolume }
        }
        let dev = ref.hasPrefix("/dev/") ? String(ref.dropFirst(5)) : ref
        return appState.volumes.first {
            $0.deviceIdentifier == dev || $0.mountPoint == ref || $0.name == ref
        }
    }

    private func pickDirectory(isTarget: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.updateSelectedTask {
                if isTarget {
                    $0.targetRef = url.path
                    $0.targetDisplayName = url.lastPathComponent
                } else {
                    $0.sourceRef = url.path
                    $0.sourceDisplayName = url.lastPathComponent
                }
            }
        }
    }

    private func icon(for severity: PreflightSeverity) -> String {
        switch severity {
        case .info: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocker: return "xmark.octagon.fill"
        }
    }

    private func color(for severity: PreflightSeverity) -> Color {
        switch severity {
        case .info: return .green
        case .warning: return .orange
        case .blocker: return .red
        }
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df
    }()
}
