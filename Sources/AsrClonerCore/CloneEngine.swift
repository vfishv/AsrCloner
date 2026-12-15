import Foundation
import Darwin

public enum CloneEngineError: Error, LocalizedError {
    case preflightBlocked([PreflightIssue])
    case helperBinaryNotFound
    case cancelled
    case processFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .preflightBlocked(issues):
            let lines = issues.map { "- \($0.title): \($0.detail)" }.joined(separator: "\n")
            return "安全预检未通过，已阻止执行：\n\(lines)"
        case .helperBinaryNotFound:
            return "未找到 asrcloner 命令行辅助引擎，无法以管理员权限启动克隆任务。"
        case .cancelled:
            return "任务已被用户取消。"
        case let .processFailed(code, stderr):
            return "克隆命令退出失败（退出码 \(code)）：\n\(stderr)"
        }
    }
}

public struct CloneJobSpec: Codable, Equatable {
    public let taskID: UUID?
    public let taskName: String
    public let sourceRef: String
    public let targetRef: String
    public let mode: CloneMode
    public let options: CloneOptions

    public init(
        taskID: UUID? = nil,
        taskName: String,
        sourceRef: String,
        targetRef: String,
        mode: CloneMode,
        options: CloneOptions
    ) {
        self.taskID = taskID
        self.taskName = taskName
        self.sourceRef = sourceRef
        self.targetRef = targetRef
        self.mode = mode
        self.options = options
    }
}

public final class CloneEngine {
    public typealias ProgressHandler = (CloneProgress) -> Void

    private let discovery: DiskDiscoveryService
    private let preflight: PreflightChecker
    private let powerAssertion = PowerAssertionService()
    private let helperClient = PrivilegedHelperClient()
    private let lock = NSLock()
    private var activeProcess: Process?
    private var caffeinateProcess: Process?
    private var activeHelperRequestID: String?
    private var isCancelledFlag = false
    private var isPausedFlag = false
    private var lastActivePhase: ClonePhase = .copying
    private var lastPercent: Double?
    private var activeEmitHandler: ProgressHandler?

    public init(
        discovery: DiskDiscoveryService = DiskDiscoveryService(),
        preflight: PreflightChecker = PreflightChecker()
    ) {
        self.discovery = discovery
        self.preflight = preflight
    }

    public static var isRunningAsRoot: Bool {
        geteuid() == 0
    }

    public var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPausedFlag
    }

    @discardableResult
    public func pause() -> Bool {
        lock.lock()
        let reqID = activeHelperRequestID
        let proc = activeProcess
        let alreadyPaused = isPausedFlag
        let pct = lastPercent
        let emit = activeEmitHandler
        if reqID == nil, let proc = proc, proc.isRunning, !alreadyPaused {
            let pid = proc.processIdentifier
            if Darwin.kill(pid, SIGSTOP) == 0 {
                isPausedFlag = true
                lock.unlock()
                emit?(CloneProgress(phase: .paused, percent: pct, message: L10n.t("engine.paused")))
                return true
            }
            lock.unlock()
            return false
        }
        lock.unlock()

        if let reqID = reqID {
            do {
                try helperClient.pauseClone(requestID: reqID)
                lock.lock()
                isPausedFlag = true
                lock.unlock()
                return true
            } catch {
                return false
            }
        }
        return false
    }

    @discardableResult
    public func resume() -> Bool {
        lock.lock()
        let reqID = activeHelperRequestID
        let proc = activeProcess
        let wasPaused = isPausedFlag
        let phase = lastActivePhase
        let pct = lastPercent
        let emit = activeEmitHandler
        if reqID == nil, let proc = proc, proc.isRunning, wasPaused {
            let pid = proc.processIdentifier
            if Darwin.kill(pid, SIGCONT) == 0 {
                isPausedFlag = false
                lock.unlock()
                emit?(CloneProgress(phase: phase, percent: pct, message: L10n.t("engine.resumed")))
                return true
            }
            lock.unlock()
            return false
        }
        lock.unlock()

        if let reqID = reqID {
            do {
                try helperClient.resumeClone(requestID: reqID)
                lock.lock()
                isPausedFlag = false
                lock.unlock()
                return true
            } catch {
                return false
            }
        }
        return false
    }

    public func cancel() {
        lock.lock()
        isCancelledFlag = true
        let wasPaused = isPausedFlag
        isPausedFlag = false
        let proc = activeProcess
        let caff = caffeinateProcess
        let reqID = activeHelperRequestID
        lock.unlock()

        if let reqID = reqID {
            try? helperClient.cancelClone(requestID: reqID)
        }
        if let proc = proc, proc.isRunning {
            if wasPaused {
                // Always wake stopped process first so SIGTERM is delivered immediately
                _ = Darwin.kill(proc.processIdentifier, SIGCONT)
            }
            proc.terminate()
        }
        if let caff = caff, caff.isRunning {
            caff.terminate()
        }
    }

    private func resetCancellation() {
        lock.lock()
        isCancelledFlag = false
        isPausedFlag = false
        lastActivePhase = .copying
        lastPercent = nil
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledFlag
    }

    /// Executes a clone job directly (ideal for CLI with sudo, LaunchDaemon, or Dry-Run).
    public func execute(
        job: CloneJobSpec,
        dryRun: Bool = false,
        progressFilePath: String? = nil,
        onProgress: ProgressHandler? = nil
    ) throws -> RunHistoryEntry {
        resetCancellation()
        let startedAt = Date()
        var logLines: [String] = []

        func emit(_ progress: CloneProgress) {
            lock.lock()
            if progress.phase != .paused {
                lastActivePhase = progress.phase
            }
            if let pct = progress.percent {
                lastPercent = pct
            }
            lock.unlock()
            if let raw = progress.rawLine {
                logLines.append(raw)
            } else {
                logLines.append("[\(progress.phase.displayName)] \(progress.message)")
            }
            if let path = progressFilePath {
                Self.appendProgressJSONL(progress, to: path)
            }
            onProgress?(progress)
        }

        lock.lock()
        activeEmitHandler = emit
        lock.unlock()
        defer {
            lock.lock()
            activeEmitHandler = nil
            isPausedFlag = false
            lock.unlock()
        }

        emit(CloneProgress(phase: .preflight, percent: nil, message: "正在执行磁盘与容量安全预检..."))

        let volumes = (try? discovery.discoverAllVolumes(includeSpecialVolumes: true)) ?? []
        let srcVol = try? discovery.resolveVolume(reference: job.sourceRef, from: volumes)
        let tgtVol = try? discovery.resolveVolume(reference: job.targetRef, from: volumes)

        let srcSnaps: [APFSSnapshotInfo]? = (job.mode == .snapshotRestore || job.mode == .snapshotDelta)
            ? (try? discovery.listSnapshots(for: srcVol?.preferredASRSourcePath ?? job.sourceRef))
            : nil
        let tgtSnaps: [APFSSnapshotInfo]? = (job.mode == .snapshotDelta)
            ? (try? discovery.listSnapshots(for: tgtVol?.preferredASRTargetPath ?? job.targetRef))
            : nil

        let report = preflight.evaluate(
            sourceRef: job.sourceRef,
            targetRef: job.targetRef,
            mode: job.mode,
            options: job.options,
            knownVolumes: volumes,
            sourceSnapshots: srcSnaps,
            targetSnapshots: tgtSnaps
        )

        for issue in report.issues {
            emit(CloneProgress(phase: .preflight, percent: nil, message: "[\(issue.severity.rawValue.uppercased())] \(issue.title): \(issue.detail)"))
        }

        if report.hasBlockers {
            let blockers = report.issues.filter { $0.severity == .blocker }
            emit(CloneProgress(phase: .failed, percent: nil, message: "预检发现阻塞项，任务已安全中止。"))
            throw CloneEngineError.preflightBlocked(blockers)
        }

        let sourcePath = preflight.resolveSourcePath(raw: job.sourceRef, volume: srcVol, mode: job.mode)
        let targetPath = preflight.resolveTargetPath(raw: job.targetRef, volume: tgtVol, mode: job.mode)
        let specs = ASRCommandBuilder.buildCommands(
            sourcePath: sourcePath,
            targetPath: targetPath,
            mode: job.mode,
            options: job.options
        )
        let commandPreview = specs.map { $0.shellEscapedCommand }.joined(separator: " && ")

        if dryRun {
            emit(CloneProgress(phase: .completed, percent: 100, message: "Dry-Run 预览完成，未对任何磁盘执行写入。"))
            return RunHistoryEntry(
                taskID: job.taskID,
                taskName: job.taskName,
                mode: job.mode,
                source: report.sourceDescription,
                target: report.targetDescription,
                startedAt: startedAt,
                finishedAt: Date(),
                status: .succeeded,
                isDryRun: true,
                commandPreview: commandPreview,
                exitCode: 0,
                logOutput: logLines.joined(separator: "\n")
            )
        }

        // Prevent system & disk idle sleep via IOKit Power Assertion + caffeinate
        if job.options.preventSleep {
            let asserted = powerAssertion.beginPreventSleep(reason: "AsrCloner 正在克隆 \(job.taskName)")
            startCaffeinate()
            emit(CloneProgress(phase: .preflight, percent: nil, message: asserted ? "已激活 IOKit + caffeinate 防休眠保护" : "已激活 caffeinate 防休眠保护"))
        }
        defer {
            powerAssertion.endPreventSleep()
            stopCaffeinate()
        }

        let parser = ASROutputParser()
        var lastExitCode: Int32 = 0

        for spec in specs {
            if isCancelled {
                emit(CloneProgress(phase: .cancelled, percent: nil, message: "任务已取消。"))
                return RunHistoryEntry(
                    taskID: job.taskID,
                    taskName: job.taskName,
                    mode: job.mode,
                    source: report.sourceDescription,
                    target: report.targetDescription,
                    startedAt: startedAt,
                    finishedAt: Date(),
                    status: .cancelled,
                    isDryRun: false,
                    commandPreview: commandPreview,
                    exitCode: 130,
                    logOutput: logLines.joined(separator: "\n")
                )
            }

            if spec.executable.hasSuffix("tmutil") {
                emit(CloneProgress(phase: .snapshotting, percent: nil, message: "正在创建本地 APFS 快照..."))
            } else {
                emit(CloneProgress(phase: .validating, percent: 0, message: "启动命令: \(spec.shellEscapedCommand)"))
            }

            let exitCode = try runStreamingProcess(
                executable: spec.executable,
                arguments: spec.arguments,
                onLine: { line in
                    if let progress = parser.parse(line: line, mode: job.mode) {
                        emit(progress)
                    }
                }
            )
            lastExitCode = exitCode

            if isCancelled {
                emit(CloneProgress(phase: .cancelled, percent: nil, message: "任务已被取消。"))
                return RunHistoryEntry(
                    taskID: job.taskID,
                    taskName: job.taskName,
                    mode: job.mode,
                    source: report.sourceDescription,
                    target: report.targetDescription,
                    startedAt: startedAt,
                    finishedAt: Date(),
                    status: .cancelled,
                    isDryRun: false,
                    commandPreview: commandPreview,
                    exitCode: 130,
                    logOutput: logLines.joined(separator: "\n")
                )
            }

            if exitCode != 0 {
                emit(CloneProgress(phase: .failed, percent: nil, message: "命令退出码 \(exitCode): \(spec.executable)"))
                return RunHistoryEntry(
                    taskID: job.taskID,
                    taskName: job.taskName,
                    mode: job.mode,
                    source: report.sourceDescription,
                    target: report.targetDescription,
                    startedAt: startedAt,
                    finishedAt: Date(),
                    status: .failed,
                    isDryRun: false,
                    commandPreview: commandPreview,
                    exitCode: exitCode,
                    logOutput: logLines.joined(separator: "\n")
                )
            }
        }

        // Release sleep guards before running post-flight eject / sleep actions
        powerAssertion.endPreventSleep()
        stopCaffeinate()

        // Execute optional Post-Run Action (only on successful non-dry-run completion)
        if job.options.postRunAction != .none {
            runPostFlightAction(
                action: job.options.postRunAction,
                targetPath: targetPath,
                targetVolume: tgtVol,
                emit: emit
            )
        }

        emit(CloneProgress(phase: .completed, percent: 100, message: "克隆与校验全部完成。"))

        return RunHistoryEntry(
            taskID: job.taskID,
            taskName: job.taskName,
            mode: job.mode,
            source: report.sourceDescription,
            target: report.targetDescription,
            startedAt: startedAt,
            finishedAt: Date(),
            status: .succeeded,
            isDryRun: false,
            commandPreview: commandPreview,
            exitCode: lastExitCode,
            logOutput: logLines.joined(separator: "\n")
        )
    }

    private func runPostFlightAction(
        action: PostRunAction,
        targetPath: String,
        targetVolume: CloneVolume?,
        emit: (CloneProgress) -> Void
    ) {
        let shouldEject = (action == .ejectTarget || action == .ejectAndSleep)
        let shouldSleep = (action == .sleepMac || action == .ejectAndSleep)

        if shouldEject {
            // Strict guard: never attempt to unmount `/` or the active boot volume
            let isBoot = targetPath == "/" || (targetVolume?.isCurrentBootVolume == true)
            if isBoot {
                emit(CloneProgress(phase: .finalizing, percent: 99, message: L10n.t("post.eject_skipped_boot")))
            } else {
                let unmountTarget = targetVolume?.deviceNode ?? targetPath
                emit(CloneProgress(phase: .finalizing, percent: 99, message: L10n.t("post.ejecting", unmountTarget)))
                let res = try? SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["unmount", unmountTarget])
                if res?.exitCode == 0 {
                    emit(CloneProgress(phase: .finalizing, percent: 99, message: L10n.t("post.eject_ok", unmountTarget)))
                } else {
                    let errMsg = res?.stderrString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    emit(CloneProgress(phase: .finalizing, percent: 99, message: L10n.t("post.eject_warn", errMsg)))
                }
            }
        }

        if shouldSleep {
            emit(CloneProgress(phase: .finalizing, percent: 100, message: L10n.t("post.sleep_scheduled")))
            // Delay 3 seconds asynchronously so history persistence, Unix socket delivery, and notifications complete before sleep
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0) {
                _ = try? SystemCommandRunner.run("/usr/bin/pmset", arguments: ["sleepnow"])
            }
        }
    }

    /// Executes a clone job from a non-root GUI app.
    /// Automatically prefers the installed persistent root LaunchDaemon (`com.folderv.asrcloner.helper`) for passwordless execution;
    /// falls back to a one-time macOS administrator prompt via the bundled `asrcloner` CLI if the daemon is not installed.
    public func executePrivilegedFromGUI(
        job: CloneJobSpec,
        helperPath: String? = nil,
        onProgress: ProgressHandler? = nil
    ) throws -> RunHistoryEntry {
        resetCancellation()

        // If already root, run directly
        if Self.isRunningAsRoot {
            return try execute(job: job, dryRun: false, onProgress: onProgress)
        }

        // Run preflight first in-process so we never invoke root helper or prompt for password if blocked
        let report = preflight.evaluate(
            sourceRef: job.sourceRef,
            targetRef: job.targetRef,
            mode: job.mode,
            options: job.options
        )
        if report.hasBlockers {
            throw CloneEngineError.preflightBlocked(report.issues.filter { $0.severity == .blocker })
        }

        // Fast path: Use installed persistent root LaunchDaemon (com.folderv.asrcloner.helper) — zero password prompt!
        if let ping = helperClient.ping(), ping.euid == 0 {
            let reqID = UUID().uuidString
            lock.lock()
            activeHelperRequestID = reqID
            lock.unlock()

            if job.options.preventSleep {
                powerAssertion.beginPreventSleep(reason: "AsrCloner 正在通过 Root 辅助服务克隆 \(job.taskName)")
            }
            defer {
                powerAssertion.endPreventSleep()
                lock.lock()
                activeHelperRequestID = nil
                lock.unlock()
            }

            onProgress?(CloneProgress(phase: .preflight, percent: nil, message: "已连接持久化 Root 辅助服务 (PID \(ping.pid))，免密启动中..."))
            return try helperClient.runClone(requestID: reqID, job: job, onProgress: onProgress)
        }

        guard let cliPath = helperPath ?? Self.locateHelperBinary() else {
            throw CloneEngineError.helperBinaryNotFound
        }

        let startedAt = Date()
        let tempDir = FileManager.default.temporaryDirectory
        let runID = UUID().uuidString
        let jobFileURL = tempDir.appendingPathComponent("asrcloner-job-\(runID).json")
        let progressFileURL = tempDir.appendingPathComponent("asrcloner-progress-\(runID).jsonl")
        let resultFileURL = tempDir.appendingPathComponent("asrcloner-result-\(runID).json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        try encoder.encode(job).write(to: jobFileURL)
        FileManager.default.createFile(atPath: progressFileURL.path, contents: nil)

        defer {
            try? FileManager.default.removeItem(at: jobFileURL)
            try? FileManager.default.removeItem(at: progressFileURL)
            try? FileManager.default.removeItem(at: resultFileURL)
        }

        let shellCmd = [
            CommandSpec.shellEscape(cliPath),
            "run-job-file",
            CommandSpec.shellEscape(jobFileURL.path),
            "--progress-file",
            CommandSpec.shellEscape(progressFileURL.path),
            "--result-file",
            CommandSpec.shellEscape(resultFileURL.path)
        ].joined(separator: " ")

        let appleScriptEscaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(appleScriptEscaped)\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        lock.lock()
        activeProcess = process
        lock.unlock()

        if job.options.preventSleep {
            powerAssertion.beginPreventSleep(reason: "AsrCloner 正在执行管理员克隆任务 \(job.taskName)")
        }
        defer {
            powerAssertion.endPreventSleep()
        }

        onProgress?(CloneProgress(phase: .preflight, percent: nil, message: "等待 macOS 管理员权限授权..."))
        try process.run()

        // Background tail loop for live progress JSONL
        var readOffset: UInt64 = 0
        var collectedLogs: [String] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let pollNewLines = {
            guard let handle = try? FileHandle(forReadingFrom: progressFileURL) else { return }
            defer { try? handle.close() }
            handle.seek(toFileOffset: readOffset)
            let data = handle.readDataToEndOfFile()
            if !data.isEmpty {
                readOffset += UInt64(data.count)
                if let text = String(data: data, encoding: .utf8) {
                    for line in text.components(separatedBy: .newlines) where !line.isEmpty {
                        if let lineData = line.data(using: .utf8),
                           let progress = try? decoder.decode(CloneProgress.self, from: lineData) {
                            if let raw = progress.rawLine {
                                collectedLogs.append(raw)
                            } else {
                                collectedLogs.append("[\(progress.phase.displayName)] \(progress.message)")
                            }
                            onProgress?(progress)
                        }
                    }
                }
            }
        }

        while process.isRunning {
            pollNewLines()
            Thread.sleep(forTimeInterval: 0.25)
        }
        pollNewLines()

        let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrStr = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        lock.lock()
        activeProcess = nil
        lock.unlock()

        // Prefer structured result written by the root helper
        if let resultData = try? Data(contentsOf: resultFileURL) {
            let resDecoder = JSONDecoder()
            resDecoder.dateDecodingStrategy = .iso8601
            if let entry = try? resDecoder.decode(RunHistoryEntry.self, from: resultData) {
                return entry
            }
        }

        if isCancelled {
            return RunHistoryEntry(
                taskID: job.taskID,
                taskName: job.taskName,
                mode: job.mode,
                source: report.sourceDescription,
                target: report.targetDescription,
                startedAt: startedAt,
                finishedAt: Date(),
                status: .cancelled,
                isDryRun: false,
                commandPreview: report.plannedCommands.joined(separator: " && "),
                exitCode: 130,
                logOutput: collectedLogs.joined(separator: "\n")
            )
        }

        let status: TaskRunStatus = process.terminationStatus == 0 ? .succeeded : .failed
        if !stderrStr.isEmpty {
            collectedLogs.append(stderrStr)
        }
        return RunHistoryEntry(
            taskID: job.taskID,
            taskName: job.taskName,
            mode: job.mode,
            source: report.sourceDescription,
            target: report.targetDescription,
            startedAt: startedAt,
            finishedAt: Date(),
            status: status,
            isDryRun: false,
            commandPreview: report.plannedCommands.joined(separator: " && "),
            exitCode: process.terminationStatus,
            logOutput: collectedLogs.joined(separator: "\n")
        )
    }

    public static func locateHelperBinary() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        // 1. Inside .app bundle Contents/Helpers/asrcloner
        let bundleHelpers = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/asrcloner").path
        candidates.append(bundleHelpers)

        // 2. Sibling of current executable (e.g. .build/debug/asrcloner or .build/release/asrcloner)
        if let execURL = Bundle.main.executableURL {
            candidates.append(execURL.deletingLastPathComponent().appendingPathComponent("asrcloner").path)
        }
        if let arg0 = CommandLine.arguments.first {
            let sibling = URL(fileURLWithPath: arg0).deletingLastPathComponent().appendingPathComponent("asrcloner").path
            candidates.append(sibling)
        }

        // 3. Installed system paths
        candidates.append("/usr/local/bin/asrcloner")
        candidates.append("/opt/homebrew/bin/asrcloner")

        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    // MARK: - Streaming Process Helpers

    private func runStreamingProcess(
        executable: String,
        arguments: [String],
        onLine: @escaping (String) -> Void
    ) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        lock.lock()
        activeProcess = process
        lock.unlock()

        let lineQueue = DispatchQueue(label: "com.folderv.asrcloner.stream")
        var buffer = Data()

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            lineQueue.sync {
                buffer.append(chunk)
                while let splitIdx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<splitIdx)
                    buffer.removeSubrange(buffer.startIndex...splitIdx)
                    if !lineData.isEmpty, let line = String(data: lineData, encoding: .utf8) {
                        onLine(line)
                    }
                }
            }
        }

        try process.run()
        process.waitUntilExit()

        pipe.fileHandleForReading.readabilityHandler = nil
        let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
        lineQueue.sync {
            if !remaining.isEmpty {
                buffer.append(remaining)
            }
            if !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8) {
                for line in tail.components(separatedBy: CharacterSet.newlines) where !line.isEmpty {
                    onLine(line)
                }
            }
            buffer.removeAll()
        }

        lock.lock()
        activeProcess = nil
        lock.unlock()

        return process.terminationStatus
    }

    private func startCaffeinate() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        // -i prevent idle sleep, -m prevent disk idle sleep, -s prevent system sleep (AC), -u declare user active
        proc.arguments = ["-imsu", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        if (try? proc.run()) != nil {
            lock.lock()
            caffeinateProcess = proc
            lock.unlock()
        }
    }

    private func stopCaffeinate() {
        lock.lock()
        let proc = caffeinateProcess
        caffeinateProcess = nil
        lock.unlock()
        if let proc = proc, proc.isRunning {
            proc.terminate()
        }
    }

    private static func appendProgressJSONL(_ progress: CloneProgress, to path: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(progress) else { return }
        data.append(0x0A)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: data)
            return
        }
        if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        }
    }
}
