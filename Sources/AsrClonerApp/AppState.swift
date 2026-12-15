import Foundation
import SwiftUI
import AppKit
import AsrClonerCore

public enum SidebarTab: String, CaseIterable, Identifiable {
    case tasks
    case volumes
    case history
    case settings

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .tasks: return L10n.t("tab.tasks")
        case .volumes: return L10n.t("tab.volumes")
        case .history: return L10n.t("tab.history")
        case .settings: return L10n.t("tab.settings")
        }
    }

    public var systemImage: String {
        switch self {
        case .tasks: return "arrow.2.squarepath"
        case .volumes: return "externaldrive"
        case .history: return "clock"
        case .settings: return "gearshape"
        }
    }
}

public enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .system: return L10n.t("settings.appearance_system")
        case .light: return L10n.t("settings.appearance_light")
        case .dark: return L10n.t("settings.appearance_dark")
        }
    }

    public var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.fill"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var activeTab: SidebarTab = .tasks

    // Display language (instant live switch across UI, Menu Bar & Core Engine)
    @Published var language: AppLanguage {
        didSet {
            L10n.shared.language = language
            recomputePreflight()
            if let vol = inspectedVolume {
                inspectVolume(vol)
            }
        }
    }

    // Appearance mode (Follow System / Light / Dark, persisted in UserDefaults)
    @Published var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "asrcloner.appearance")
            applyAppearance()
        }
    }

    // Menu bar resident preferences (persisted in UserDefaults)
    @Published var keepInMenuBarOnClose: Bool {
        didSet {
            UserDefaults.standard.set(keepInMenuBarOnClose, forKey: "asrcloner.keepInMenuBarOnClose")
        }
    }
    @Published var hideDockIconWhenClosed: Bool {
        didSet {
            UserDefaults.standard.set(hideDockIconWhenClosed, forKey: "asrcloner.hideDockIconWhenClosed")
        }
    }

    // Disk & Volume state
    @Published var containers: [APFSContainerInfo] = []
    @Published var volumes: [CloneVolume] = []
    @Published var isRefreshingDisks: Bool = false
    @Published var diskErrorMessage: String?

    // Tasks state
    @Published var tasks: [CloneTask] = []
    @Published var selectedTaskID: UUID?

    // Preflight state
    @Published var preflightReport: PreflightReport?
    @Published var sourceSnapshots: [APFSSnapshotInfo] = []
    @Published var targetSnapshots: [APFSSnapshotInfo] = []

    // Execution state
    @Published var isRunning: Bool = false
    @Published var isPaused: Bool = false
    @Published var runningTaskID: UUID?
    @Published var currentProgress: CloneProgress = CloneProgress(phase: .idle, percent: nil, message: "准备就绪")
    @Published var liveLogs: [String] = []
    @Published var showEraseConfirmSheet: Bool = false
    @Published var alertTitle: String?
    @Published var alertMessage: String?

    // Volumes & Snapshots Inspector state
    @Published var inspectedVolumeID: String?
    @Published var inspectedSnapshots: [APFSSnapshotInfo] = []
    @Published var inspectedBootReport: BootabilityReport?
    @Published var isInspectingVolume: Bool = false
    @Published var mountedSnapshotPaths: [String: String] = [:]
    @Published var isMountingSnapshotID: String?

    // New External Drive Setup Assistant state
    @Published var showDriveSetupSheet: Bool = false
    @Published var externalDiskCandidates: [ExternalDiskCandidate] = []
    @Published var isLoadingExternalDisks: Bool = false
    @Published var isFormattingDisk: Bool = false

    // History state
    @Published var history: [RunHistoryEntry] = []
    @Published var selectedHistoryID: UUID?

    // Permission state (Full Disk Access / Root / Tools)
    @Published var permissionReport: PermissionStatusReport = PermissionService().inspectPermissions()

    // Privileged Root Helper Daemon state (Root LaunchDaemon)
    @Published var helperDaemonStatus: HelperPingResponse?
    @Published var isUpdatingHelperDaemon: Bool = false
    @Published var showHelperSetupBanner: Bool = true
    @Published var showHelperManageSheet: Bool = false
    @Published var interruptedJobRecord: ActiveJobRecord?
    @Published var reattachedNotice: String?

    private var activeDaemonRequestID: String?
    private var isAttachingToDaemon = false

    private let discovery = DiskDiscoveryService()
    private let preflight = PreflightChecker()
    private let permissions = PermissionService()
    private let helperClient = PrivilegedHelperClient()
    private let helperInstaller = PrivilegedHelperInstaller()
    private let engine = CloneEngine()
    private let store = TaskStore()
    let scheduler = SchedulerService()

    init() {
        self.language = L10n.shared.language
        let defaults = UserDefaults.standard
        if let rawAppearance = defaults.string(forKey: "asrcloner.appearance"),
           let parsedAppearance = AppAppearance(rawValue: rawAppearance) {
            self.appearance = parsedAppearance
        } else {
            self.appearance = .system
        }
        if defaults.object(forKey: "asrcloner.keepInMenuBarOnClose") == nil {
            self.keepInMenuBarOnClose = true
        } else {
            self.keepInMenuBarOnClose = defaults.bool(forKey: "asrcloner.keepInMenuBarOnClose")
        }
        self.hideDockIconWhenClosed = defaults.bool(forKey: "asrcloner.hideDockIconWhenClosed")

        applyAppearance()
        loadPersistedData()
        refreshPermissions()
        refreshHelperDaemonStatus()
        refreshDisks()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshPermissions()
            self?.refreshHelperDaemonStatus()
        }
    }

    func applyAppearance() {
        let target = appearance.nsAppearance
        DispatchQueue.main.async {
            NSApp?.appearance = target
            for window in NSApp?.windows ?? [] {
                window.appearance = target
            }
        }
    }

    func refreshPermissions() {
        let report = permissions.inspectPermissions()
        let changed = report.fullDiskAccess != permissionReport.fullDiskAccess
        permissionReport = report
        if changed {
            recomputePreflight()
        }
    }

    func refreshHelperDaemonStatus() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let ping = self.helperClient.ping()
            let jobRec = (ping?.activeJobState != nil) ? self.helperClient.getActiveJobRecord() : nil

            DispatchQueue.main.async {
                self.helperDaemonStatus = ping
                if ping != nil {
                    self.showHelperSetupBanner = false
                }
                guard let rec = jobRec else {
                    self.interruptedJobRecord = nil
                    return
                }
                switch rec.state {
                case .running, .paused:
                    self.interruptedJobRecord = nil
                    self.isPaused = (rec.state == .paused)
                    if !self.isRunning && !self.isAttachingToDaemon {
                        self.attachToRunningDaemonJob(initialRecord: rec)
                    }
                case .finished:
                    self.interruptedJobRecord = nil
                    if !self.isRunning, let entry = rec.finishedEntry {
                        self.reconcileFinishedBackgroundJob(record: rec, entry: entry)
                    }
                case .interrupted:
                    self.interruptedJobRecord = rec
                }
            }
        }
    }

    private func reconcileFinishedBackgroundJob(record: ActiveJobRecord, entry: RunHistoryEntry) {
        if !history.contains(where: { $0.id == entry.id }) {
            try? store.appendHistory(entry)
            history = store.loadHistory()
        }
        if let tid = entry.taskID, let idx = tasks.firstIndex(where: { $0.id == tid }) {
            tasks[idx].lastRunDate = entry.finishedAt
            tasks[idx].lastStatus = entry.status
            saveTasks()
        }
        helperClient.clearFinishedJob(requestID: record.requestID)
        reattachedNotice = entry.status == .succeeded
            ? "后台任务「\(entry.taskName)」已在你离开/重新登录期间顺利完成（耗时 \(ByteFormatter.durationString(from: entry.durationSeconds))）。"
            : "后台任务「\(entry.taskName)」已在你离开期间结束（状态：\(entry.status.rawValue)，退出码 \(entry.exitCode)），详情见历史日志。"
        refreshDisks()
    }

    func attachToRunningDaemonJob(initialRecord: ActiveJobRecord) {
        guard !isAttachingToDaemon else { return }
        isAttachingToDaemon = true
        isRunning = true
        runningTaskID = initialRecord.job.taskID
        activeDaemonRequestID = initialRecord.requestID
        if let tid = initialRecord.job.taskID, tasks.contains(where: { $0.id == tid }) {
            selectedTaskID = tid
            activeTab = .tasks
        }
        currentProgress = initialRecord.lastProgress
        liveLogs = initialRecord.recentLogs
        reattachedNotice = "已自动重连后台运行中的克隆任务「\(initialRecord.job.taskName)」（注销/重新登录期间任务未中断）"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let entry = try self.helperClient.attachActiveClone(
                    onInitialRecord: { rec in
                        DispatchQueue.main.async {
                            self.liveLogs = rec.recentLogs
                            self.currentProgress = rec.lastProgress
                        }
                    },
                    onProgress: { progress in
                        self.pushProgressOnMain(progress)
                    }
                )
                try? self.store.appendHistory(entry)
                self.helperClient.clearFinishedJob(requestID: initialRecord.requestID)

                DispatchQueue.main.async {
                    self.isAttachingToDaemon = false
                    self.isRunning = false
                    self.runningTaskID = nil
                    self.activeDaemonRequestID = nil
                    self.history = self.store.loadHistory()
                    if let tid = entry.taskID, let idx = self.tasks.firstIndex(where: { $0.id == tid }) {
                        self.tasks[idx].lastRunDate = entry.finishedAt
                        self.tasks[idx].lastStatus = entry.status
                        self.saveTasks()
                    }
                    if entry.status == .succeeded {
                        self.currentProgress = CloneProgress(phase: .completed, percent: 100, message: "后台克隆任务已成功完成！")
                        self.reattachedNotice = nil
                        self.refreshDisks()
                        self.sendCompletionNotification(
                            title: "AsrCloner 后台克隆完成",
                            body: "任务「\(entry.taskName)」已成功完成（耗时 \(ByteFormatter.durationString(from: entry.durationSeconds))）。"
                        )
                    } else if entry.status == .cancelled {
                        self.currentProgress = CloneProgress(phase: .cancelled, percent: nil, message: "任务已取消")
                    } else {
                        self.currentProgress = CloneProgress(phase: .failed, percent: nil, message: "任务失败（退出码 \(entry.exitCode)）")
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isAttachingToDaemon = false
                    self.isRunning = false
                    self.runningTaskID = nil
                    self.activeDaemonRequestID = nil
                    self.liveLogs.append("[重连提示] \(error.localizedDescription)")
                }
            }
        }
    }

    func dismissInterruptedJob() {
        if let reqID = interruptedJobRecord?.requestID {
            helperClient.clearFinishedJob(requestID: reqID)
        }
        interruptedJobRecord = nil
    }

    func resumeOrRestartInterruptedJob() {
        guard let rec = interruptedJobRecord, !isRunning else { return }
        let job = rec.job
        helperClient.clearFinishedJob(requestID: rec.requestID)
        interruptedJobRecord = nil

        if let tid = job.taskID, let matched = tasks.first(where: { $0.id == tid }) {
            selectedTaskID = matched.id
            activeTab = .tasks
            startExecution(task: matched, dryRun: false)
        } else {
            let syntheticTask = CloneTask(
                id: job.taskID ?? UUID(),
                name: job.taskName,
                sourceRef: job.sourceRef,
                sourceDisplayName: job.sourceRef,
                targetRef: job.targetRef,
                targetDisplayName: job.targetRef,
                mode: job.mode,
                options: job.options
            )
            startExecution(task: syntheticTask, dryRun: false)
        }
    }

    func installPrivilegedHelper() {
        guard !isUpdatingHelperDaemon else { return }
        guard let sourceBin = helperPathAvailable else {
            alertTitle = "未找到 asrcloner 引擎"
            alertMessage = "请先通过 scripts/build_app.sh 打包 AsrCloner.app，以确保包内包含 asrcloner 辅助程序。"
            return
        }

        isUpdatingHelperDaemon = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.helperInstaller.install(sourceBinaryPath: sourceBin)
                let ping = self.helperClient.ping()
                DispatchQueue.main.async {
                    self.isUpdatingHelperDaemon = false
                    self.helperDaemonStatus = ping
                    self.showHelperSetupBanner = false
                    if let p = ping, p.daemonFullDiskAccess == .denied {
                        self.alertTitle = "Root 辅助服务已安装"
                        self.alertMessage = "已成功安装并启动持久化 Root 辅助服务（PID \(p.pid)），后续克隆无需再输入管理员密码。\n\n提示：检测到后台服务尚未获得完全磁盘访问权限，建议在「系统设置 → 完全磁盘访问权限」中也勾选 /Library/PrivilegedHelperTools/com.folderv.asrcloner.helper。"
                    } else {
                        self.alertTitle = "Root 辅助服务已就绪"
                        self.alertMessage = "已成功安装并启动持久化 Root 特权辅助服务（\(PrivilegedHelperConstants.daemonLabel)）。\n后续克隆、删除快照及系统级定时任务均可免密直接执行，也可随时在左下角一键卸载。"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isUpdatingHelperDaemon = false
                    self.refreshHelperDaemonStatus()
                    self.alertTitle = "安装 Root 辅助服务未完成"
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func uninstallPrivilegedHelper() {
        guard !isUpdatingHelperDaemon else { return }
        isUpdatingHelperDaemon = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.helperInstaller.uninstall()
                DispatchQueue.main.async {
                    self.isUpdatingHelperDaemon = false
                    self.helperDaemonStatus = nil
                    self.alertTitle = "已卸载 Root 辅助服务"
                    self.alertMessage = "已停止并移除 \(PrivilegedHelperConstants.daemonLabel) 及相关 LaunchDaemon 配置文件。"
                }
            } catch {
                DispatchQueue.main.async {
                    self.isUpdatingHelperDaemon = false
                    self.refreshHelperDaemonStatus()
                    self.alertTitle = "卸载失败"
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func revealHelperBinaryInFinder() {
        let url = URL(fileURLWithPath: PrivilegedHelperConstants.helperInstallPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            revealAppInFinder()
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: PermissionService.fullDiskAccessSettingsURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    var selectedTask: CloneTask? {
        guard let id = selectedTaskID else { return tasks.first }
        return tasks.first { $0.id == id }
    }

    var selectedTaskIndex: Int? {
        guard let id = selectedTaskID else { return tasks.isEmpty ? nil : 0 }
        return tasks.firstIndex { $0.id == id }
    }

    var inspectedVolume: CloneVolume? {
        if let id = inspectedVolumeID {
            return volumes.first { $0.id == id }
        }
        return volumes.first
    }

    var helperPathAvailable: String? {
        CloneEngine.locateHelperBinary()
    }

    var dataDirectoryURL: URL {
        store.baseDirectory
    }

    // MARK: - Persistence

    func loadPersistedData() {
        let tasksFileExists = FileManager.default.fileExists(atPath: store.tasksFileURL.path)
        var loaded = store.loadTasks()
        if !tasksFileExists && loaded.isEmpty {
            loaded = [
                CloneTask(
                    name: L10n.t("mode.bootable.short"),
                    sourceRef: "/",
                    sourceDisplayName: L10n.t("vol.current_boot"),
                    targetRef: "",
                    targetDisplayName: L10n.t("editor.target_placeholder"),
                    mode: .bootableFull
                )
            ]
            try? store.saveTasks(loaded)
        }
        self.tasks = loaded
        self.selectedTaskID = loaded.first?.id
        self.history = store.loadHistory()
        self.selectedHistoryID = history.first?.id
    }

    func saveTasks() {
        try? store.saveTasks(tasks)
    }

    func addNewTask() {
        let bootVol = volumes.first { $0.isCurrentBootVolume }
        let newTask = CloneTask(
            name: "新建备份任务 \(tasks.count + 1)",
            sourceRef: bootVol?.preferredASRSourcePath ?? "/",
            sourceDisplayName: bootVol?.name ?? "当前启动盘",
            targetRef: "",
            targetDisplayName: "未选择目标卷",
            mode: .bootableFull
        )
        tasks.append(newTask)
        selectedTaskID = newTask.id
        activeTab = .tasks
        saveTasks()
        recomputePreflight()
    }

    func deleteTask(_ id: UUID) {
        if isRunning && runningTaskID == id {
            return
        }
        if helperDaemonStatus != nil {
            _ = try? helperClient.removeSystemSchedule(taskID: id)
        }
        scheduler.removeSchedule(for: id)
        tasks.removeAll { $0.id == id }
        if selectedTaskID == id {
            selectedTaskID = tasks.first?.id
        }
        saveTasks()
        recomputePreflight()
    }

    func updateSelectedTask(_ transform: (inout CloneTask) -> Void) {
        guard let idx = selectedTaskIndex else { return }
        var copy = tasks[idx]
        transform(&copy)
        tasks[idx] = copy
        saveTasks()
        recomputePreflight()
    }

    // MARK: - Disk Discovery

    func refreshDisks() {
        isRefreshingDisks = true
        diskErrorMessage = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let containers = try self.discovery.discoverContainers(includeSpecialVolumes: false)
                let vols = containers.flatMap { $0.volumes }
                DispatchQueue.main.async {
                    self.containers = containers
                    self.volumes = vols
                    self.isRefreshingDisks = false
                    if self.inspectedVolumeID == nil {
                        self.inspectedVolumeID = vols.first?.id
                    }
                    self.syncTaskDisplayNames()
                    self.recomputePreflight()
                    if let inspected = self.inspectedVolume {
                        self.inspectVolume(inspected)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.diskErrorMessage = error.localizedDescription
                    self.isRefreshingDisks = false
                }
            }
        }
    }

    private func syncTaskDisplayNames() {
        var changed = false
        for i in tasks.indices {
            if let src = try? discovery.resolveVolume(reference: tasks[i].sourceRef, from: volumes) {
                if tasks[i].sourceDisplayName != src.name {
                    tasks[i].sourceDisplayName = src.name
                    changed = true
                }
            }
            if let tgt = try? discovery.resolveVolume(reference: tasks[i].targetRef, from: volumes) {
                if tasks[i].targetDisplayName != tgt.name {
                    tasks[i].targetDisplayName = tgt.name
                    changed = true
                }
            }
        }
        if changed {
            saveTasks()
        }
    }

    // MARK: - Preflight & Snapshots for Selected Task

    func recomputePreflight() {
        guard let task = selectedTask else {
            preflightReport = nil
            return
        }
        let currentVolumes = volumes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var srcSnaps: [APFSSnapshotInfo] = []
            var tgtSnaps: [APFSSnapshotInfo] = []

            if task.mode == .snapshotRestore || task.mode == .snapshotDelta {
                let srcVol = try? self.discovery.resolveVolume(reference: task.sourceRef, from: currentVolumes)
                let srcTarget = srcVol?.preferredASRSourcePath ?? task.sourceRef
                if !srcTarget.isEmpty {
                    srcSnaps = (try? self.discovery.listSnapshots(for: srcTarget)) ?? []
                }
            }
            if task.mode == .snapshotDelta {
                let tgtVol = try? self.discovery.resolveVolume(reference: task.targetRef, from: currentVolumes)
                let tgtTarget = tgtVol?.preferredASRTargetPath ?? task.targetRef
                if !tgtTarget.isEmpty {
                    tgtSnaps = (try? self.discovery.listSnapshots(for: tgtTarget)) ?? []
                }
            }

            let report = self.preflight.evaluate(
                sourceRef: task.sourceRef,
                targetRef: task.targetRef,
                mode: task.mode,
                options: task.options,
                knownVolumes: currentVolumes,
                sourceSnapshots: (task.mode == .snapshotRestore || task.mode == .snapshotDelta) ? srcSnaps : nil,
                targetSnapshots: task.mode == .snapshotDelta ? tgtSnaps : nil
            )

            DispatchQueue.main.async {
                self.sourceSnapshots = srcSnaps
                self.targetSnapshots = tgtSnaps
                self.preflightReport = report
            }
        }
    }

    // MARK: - Clone Execution

    func runDryRun() {
        guard let task = selectedTask, !isRunning else { return }
        startExecution(task: task, dryRun: true)
    }

    func requestLiveClone() {
        guard let task = selectedTask, !isRunning else { return }
        if let report = preflightReport, report.hasBlockers {
            alertTitle = "安全预检未通过"
            alertMessage = report.issues
                .filter { $0.severity == .blocker }
                .map { "• \($0.title)：\($0.detail)" }
                .joined(separator: "\n")
            return
        }
        if task.mode.erasesTarget {
            showEraseConfirmSheet = true
        } else {
            startExecution(task: task, dryRun: false)
        }
    }

    func confirmAndRunLiveClone() {
        showEraseConfirmSheet = false
        guard let task = selectedTask, !isRunning else { return }
        startExecution(task: task, dryRun: false)
    }

    func pauseActiveClone() {
        guard isRunning, !isPaused else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var ok = false
            if let reqID = self.activeDaemonRequestID {
                do {
                    try self.helperClient.pauseClone(requestID: reqID)
                    ok = true
                } catch {
                    DispatchQueue.main.async {
                        self.liveLogs.append(L10n.t("engine.pause_failed", error.localizedDescription))
                    }
                    return
                }
            } else {
                ok = self.engine.pause()
            }
            DispatchQueue.main.async {
                if ok {
                    self.isPaused = true
                    self.currentProgress = CloneProgress(
                        phase: .paused,
                        percent: self.currentProgress.percent,
                        message: L10n.t("engine.paused")
                    )
                    self.liveLogs.append("[\(ClonePhase.paused.displayName)] \(L10n.t("engine.paused"))")
                } else {
                    self.liveLogs.append(L10n.t("engine.pause_unsupported"))
                }
            }
        }
    }

    func resumeActiveClone() {
        guard isRunning, isPaused else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var ok = false
            if let reqID = self.activeDaemonRequestID {
                do {
                    try self.helperClient.resumeClone(requestID: reqID)
                    ok = true
                } catch {
                    DispatchQueue.main.async {
                        self.liveLogs.append(L10n.t("engine.resume_failed", error.localizedDescription))
                    }
                    return
                }
            } else {
                ok = self.engine.resume()
            }
            DispatchQueue.main.async {
                if ok {
                    self.isPaused = false
                    self.currentProgress = CloneProgress(
                        phase: .copying,
                        percent: self.currentProgress.percent,
                        message: L10n.t("engine.resumed")
                    )
                    self.liveLogs.append("[\(ClonePhase.copying.displayName)] \(L10n.t("engine.resumed"))")
                }
            }
        }
    }

    func cancelActiveClone() {
        if let reqID = activeDaemonRequestID {
            try? helperClient.cancelClone(requestID: reqID)
        }
        engine.cancel()
        isPaused = false
        liveLogs.append("[用户操作] 正在请求中止任务...")
    }

    private func startExecution(task: CloneTask, dryRun: Bool) {
        isRunning = true
        isPaused = false
        runningTaskID = task.id
        liveLogs = ["=== \(dryRun ? "Dry-Run 预览" : "开始执行任务")：\(task.name) ==="]
        currentProgress = CloneProgress(phase: .preflight, percent: nil, message: "正在初始化...")

        let job = CloneJobSpec(
            taskID: task.id,
            taskName: task.name,
            sourceRef: task.sourceRef,
            targetRef: task.targetRef,
            mode: task.mode,
            options: task.options
        )

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let entry: RunHistoryEntry
                if dryRun {
                    entry = try self.engine.execute(job: job, dryRun: true) { progress in
                        self.pushProgressOnMain(progress)
                    }
                } else {
                    entry = try self.engine.executePrivilegedFromGUI(job: job) { progress in
                        self.pushProgressOnMain(progress)
                    }
                }

                try? self.store.appendHistory(entry)
                if !dryRun, let activeReq = self.helperClient.getActiveJobRecord(), activeReq.state == .finished {
                    self.helperClient.clearFinishedJob(requestID: activeReq.requestID)
                }

                DispatchQueue.main.async {
                    self.isRunning = false
                    self.isPaused = false
                    self.runningTaskID = nil
                    self.history = self.store.loadHistory()
                    if !dryRun, let idx = self.tasks.firstIndex(where: { $0.id == task.id }) {
                        self.tasks[idx].lastRunDate = entry.finishedAt
                        self.tasks[idx].lastStatus = entry.status
                        self.saveTasks()
                    }
                    if entry.status == .succeeded {
                        self.currentProgress = CloneProgress(
                            phase: .completed,
                            percent: 100,
                            message: dryRun ? "Dry-Run 校验通过（未写入磁盘）" : "克隆任务已成功完成！"
                        )
                        if !dryRun {
                            self.refreshDisks()
                            self.sendCompletionNotification(
                                title: "AsrCloner 克隆完成",
                                body: "任务「\(task.name)」已成功完成（耗时 \(ByteFormatter.durationString(from: entry.durationSeconds))）。"
                            )
                        }
                    } else if entry.status == .cancelled {
                        self.currentProgress = CloneProgress(phase: .cancelled, percent: nil, message: "任务已取消")
                    } else {
                        self.currentProgress = CloneProgress(phase: .failed, percent: nil, message: "任务执行失败（退出码 \(entry.exitCode)）")
                        self.alertTitle = "克隆任务未完成"
                        self.alertMessage = "退出码 \(entry.exitCode)。请查看底部日志或历史记录了解详情。"
                        if !dryRun {
                            self.sendCompletionNotification(
                                title: "AsrCloner 克隆未完成",
                                body: "任务「\(task.name)」执行失败（退出码 \(entry.exitCode)）。"
                            )
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.isPaused = false
                    self.runningTaskID = nil
                    self.currentProgress = CloneProgress(phase: .failed, percent: nil, message: error.localizedDescription)
                    self.liveLogs.append("[错误] \(error.localizedDescription)")
                    self.alertTitle = "无法启动任务"
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func pushProgressOnMain(_ progress: CloneProgress) {
        DispatchQueue.main.async {
            self.currentProgress = progress
            self.isPaused = (progress.phase == .paused)
            let line = progress.rawLine ?? "[\(progress.phase.displayName)] \(progress.message)"
            self.liveLogs.append(line)
            if self.liveLogs.count > 1000 {
                self.liveLogs.removeFirst(self.liveLogs.count - 1000)
            }
        }
    }

    // MARK: - Volume Inspector & Snapshots

    func inspectVolume(_ volume: CloneVolume) {
        inspectedVolumeID = volume.id
        isInspectingVolume = true
        inspectedSnapshots = []
        inspectedBootReport = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let snaps = self.discovery.listSnapshotsForVolume(volume)
            let boot = try? self.discovery.checkBootability(for: volume.deviceIdentifier)
            let activeMounts = self.discovery.listActiveSnapshotMountPoints()
            var mountMap: [String: String] = [:]
            for snap in snaps {
                let expected = DiskDiscoveryService.suggestedSnapshotMountPoint(for: snap.name)
                if activeMounts.contains(expected) {
                    mountMap[snap.id] = expected
                }
            }
            DispatchQueue.main.async {
                self.inspectedSnapshots = snaps
                self.inspectedBootReport = boot
                self.mountedSnapshotPaths = mountMap
                self.isInspectingVolume = false
            }
        }
    }

    func mountSnapshotAndOpenInFinder(volume: CloneVolume, snapshot: APFSSnapshotInfo) {
        if let existing = mountedSnapshotPaths[snapshot.id] {
            NSWorkspace.shared.open(URL(fileURLWithPath: existing))
            return
        }
        isMountingSnapshotID = snapshot.id
        let mountPoint = DiskDiscoveryService.suggestedSnapshotMountPoint(for: snapshot.name)
        let sourceDev = snapshot.sourceVolumeDevice ?? volume.preferredASRSourcePath

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let mountedPath: String
                if self.helperClient.ping() != nil {
                    mountedPath = try self.helperClient.mountSnapshot(
                        volumeDevice: sourceDev,
                        snapshotName: snapshot.name,
                        mountPoint: mountPoint
                    )
                } else if CloneEngine.isRunningAsRoot {
                    mountedPath = try self.discovery.mountSnapshotReadOnly(
                        volumeDevice: sourceDev,
                        snapshotName: snapshot.name,
                        mountPoint: mountPoint
                    )
                } else {
                    let srcArg = sourceDev.hasPrefix("/") ? sourceDev : "/dev/\(sourceDev)"
                    let shellCmd = "mkdir -p \(CommandSpec.shellEscape(mountPoint)) && /sbin/mount_apfs -o rdonly -s \(CommandSpec.shellEscape(snapshot.name)) \(CommandSpec.shellEscape(srcArg)) \(CommandSpec.shellEscape(mountPoint))"
                    let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    let script = "do shell script \"\(escaped)\" with administrator privileges"
                    let res = try SystemCommandRunner.run("/usr/bin/osascript", arguments: ["-e", script])
                    if res.exitCode != 0 {
                        throw DiskDiscoveryError.commandFailed(
                            command: "mount_apfs -o rdonly -s \(snapshot.name)",
                            exitCode: res.exitCode,
                            stderr: res.stderrString
                        )
                    }
                    mountedPath = mountPoint
                }

                DispatchQueue.main.async {
                    self.isMountingSnapshotID = nil
                    self.mountedSnapshotPaths[snapshot.id] = mountedPath
                    NSWorkspace.shared.open(URL(fileURLWithPath: mountedPath))
                }
            } catch {
                DispatchQueue.main.async {
                    self.isMountingSnapshotID = nil
                    self.alertTitle = L10n.t("volumes.snap_mount_failed")
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func unmountSnapshot(_ snapshot: APFSSnapshotInfo) {
        guard let mountPoint = mountedSnapshotPaths[snapshot.id] else { return }
        isMountingSnapshotID = snapshot.id

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                if self.helperClient.ping() != nil {
                    _ = try self.helperClient.unmountSnapshot(mountPoint: mountPoint)
                } else {
                    do {
                        _ = try self.discovery.unmountSnapshot(mountPoint: mountPoint)
                    } catch {
                        let shellCmd = "/sbin/umount \(CommandSpec.shellEscape(mountPoint)) && rmdir \(CommandSpec.shellEscape(mountPoint)) 2>/dev/null || true"
                        let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                        let script = "do shell script \"\(escaped)\" with administrator privileges"
                        let res = try SystemCommandRunner.run("/usr/bin/osascript", arguments: ["-e", script])
                        if res.exitCode != 0 {
                            throw error
                        }
                    }
                }
                DispatchQueue.main.async {
                    self.isMountingSnapshotID = nil
                    self.mountedSnapshotPaths.removeValue(forKey: snapshot.id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.isMountingSnapshotID = nil
                    self.alertTitle = L10n.t("volumes.snap_unmount_failed")
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - New External Drive Setup Assistant

    func refreshExternalDisks() {
        isLoadingExternalDisks = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let svc = DiskFormatService(discovery: self.discovery)
            let disks = (try? svc.discoverExternalPhysicalDisks()) ?? []
            DispatchQueue.main.async {
                self.externalDiskCandidates = disks
                self.isLoadingExternalDisks = false
            }
        }
    }

    func formatExternalDisk(
        disk: ExternalDiskCandidate,
        volumeName: String,
        filesystem: DiskFormatFilesystem,
        passphrase: String?,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        isFormattingDisk = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let output: String
                if self.helperClient.ping() != nil {
                    output = try self.helperClient.formatExternalDisk(
                        diskIdentifier: disk.deviceIdentifier,
                        volumeName: volumeName,
                        filesystem: filesystem,
                        encryptionPassphrase: passphrase
                    )
                } else {
                    let svc = DiskFormatService(discovery: self.discovery)
                    output = try svc.formatExternalDisk(
                        diskIdentifier: disk.deviceIdentifier,
                        volumeName: volumeName,
                        filesystem: filesystem,
                        encryptionPassphrase: passphrase
                    )
                }
                DispatchQueue.main.async {
                    self.isFormattingDisk = false
                    self.refreshDisks()
                    self.refreshExternalDisks()
                    completion(.success(output))
                }
            } catch {
                DispatchQueue.main.async {
                    self.isFormattingDisk = false
                    completion(.failure(error))
                }
            }
        }
    }

    func createLocalSnapshot() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let output = try self.discovery.createLocalSnapshot()
                DispatchQueue.main.async {
                    self.alertTitle = "快照已创建"
                    self.alertMessage = output.isEmpty ? "已成功创建本地 APFS 快照。" : output
                    if let vol = self.inspectedVolume {
                        self.inspectVolume(vol)
                    }
                    self.recomputePreflight()
                }
            } catch {
                DispatchQueue.main.async {
                    self.alertTitle = "创建快照失败"
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func deleteSnapshot(volume: CloneVolume, snapshot: APFSSnapshotInfo) {
        if snapshot.isSystemOSUpdateSnapshot {
            alertTitle = "禁止删除系统快照"
            alertMessage = "该快照是 macOS 签名系统卷 (SSV) 启动快照，不能删除。"
            return
        }

        let targetDev = volume.deviceIdentifier
        let snapID = snapshot.uuid.isEmpty ? snapshot.name : snapshot.uuid

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                if self.helperClient.ping() != nil {
                    _ = try self.helperClient.deleteSnapshot(volumeDevice: targetDev, snapshotUUIDOrName: snapID)
                } else if CloneEngine.isRunningAsRoot {
                    _ = try self.discovery.deleteSnapshot(volumeDevice: targetDev, snapshotUUIDOrName: snapID)
                } else {
                    // Fallback one-time admin prompt when root daemon is not installed
                    let flag = UUID(uuidString: snapID) != nil ? "-uuid" : "-name"
                    let shellCmd = "/usr/sbin/diskutil apfs deleteSnapshot \(CommandSpec.shellEscape(targetDev)) \(flag) \(CommandSpec.shellEscape(snapID))"
                    let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    let script = "do shell script \"\(escaped)\" with administrator privileges"
                    let res = try SystemCommandRunner.run("/usr/bin/osascript", arguments: ["-e", script])
                    if res.exitCode != 0 {
                        throw DiskDiscoveryError.commandFailed(command: "diskutil apfs deleteSnapshot", exitCode: res.exitCode, stderr: res.stderrString)
                    }
                }
                DispatchQueue.main.async {
                    self.alertTitle = "快照已删除"
                    self.alertMessage = "已成功删除 APFS 快照「\(snapshot.name)」。"
                    self.inspectVolume(volume)
                    self.recomputePreflight()
                }
            } catch {
                DispatchQueue.main.async {
                    self.alertTitle = "删除快照失败"
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func applyScheduleForSelectedTask() {
        guard let task = selectedTask else { return }
        if task.schedule.frequency == .manual {
            if helperDaemonStatus != nil {
                _ = try? helperClient.removeSystemSchedule(taskID: task.id)
            }
            scheduler.removeSchedule(for: task.id)
            alertTitle = "已关闭定时计划"
            alertMessage = "已移除任务「\(task.name)」的 launchd 定时任务。"
            return
        }

        // If root helper daemon is installed, install as a real system LaunchDaemon (runs unattended as root!)
        if helperDaemonStatus != nil {
            do {
                let path = try helperClient.installSystemSchedule(task: task)
                alertTitle = "系统级定时计划已安装"
                alertMessage = "已通过 Root 辅助服务写入系统级 LaunchDaemon：\n\(path)\n\n定时触发时将以 root 权限自动运行，无需交互输密码。"
            } catch {
                alertTitle = "安装系统级定时计划失败"
                alertMessage = error.localizedDescription
            }
            return
        }

        guard let cliPath = helperPathAvailable else {
            alertTitle = "未找到 asrcloner 引擎"
            alertMessage = "请先通过 scripts/build_app.sh 打包应用，或将 asrcloner 安装到 /usr/local/bin/asrcloner。"
            return
        }
        do {
            let url = try scheduler.installSchedule(for: task, cliPath: cliPath)
            alertTitle = "用户级定时计划已安装"
            alertMessage = "已写入 launchd 配置：\n\(url.path)\n\n提示：建议先点击「授权 Root 辅助服务」，即可直接安装以 root 权限自动执行的系统级 LaunchDaemon。"
        } catch {
            alertTitle = "安装定时计划失败"
            alertMessage = error.localizedDescription
        }
    }

    func clearHistory() {
        try? store.clearHistory()
        history = []
        selectedHistoryID = nil
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func sendCompletionNotification(title: String, body: String) {
        let escapedTitle = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let escapedBody = body.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(escapedBody)\" with title \"\(escapedTitle)\""
        DispatchQueue.global(qos: .utility).async {
            _ = try? SystemCommandRunner.run("/usr/bin/osascript", arguments: ["-e", script])
        }
    }
}
