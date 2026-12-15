import Foundation
import AsrClonerCore

// MARK: - Terminal Styling

enum TermStyle {
    static let isTTY: Bool = isatty(STDOUT_FILENO) != 0

    static func bold(_ s: String) -> String { isTTY ? "\u{001B}[1m\(s)\u{001B}[0m" : s }
    static func dim(_ s: String) -> String { isTTY ? "\u{001B}[2m\(s)\u{001B}[0m" : s }
    static func green(_ s: String) -> String { isTTY ? "\u{001B}[32m\(s)\u{001B}[0m" : s }
    static func yellow(_ s: String) -> String { isTTY ? "\u{001B}[33m\(s)\u{001B}[0m" : s }
    static func red(_ s: String) -> String { isTTY ? "\u{001B}[31m\(s)\u{001B}[0m" : s }
    static func cyan(_ s: String) -> String { isTTY ? "\u{001B}[36m\(s)\u{001B}[0m" : s }

    static func progressBar(percent: Double?, width: Int = 24) -> String {
        guard let pct = percent else {
            return "[" + String(repeating: "·", count: width) + "]  --%"
        }
        let clamped = max(0, min(100, pct))
        let filled = Int((clamped / 100.0 * Double(width)).rounded())
        let empty = max(0, width - filled)
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: empty)
        return String(format: "[%@] %3d%%", bar, Int(clamped.rounded()))
    }
}

// MARK: - Argument Helper

struct CLIArgs {
    let raw: [String]

    func hasFlag(_ names: String...) -> Bool {
        raw.contains { names.contains($0) }
    }

    func value(for names: String...) -> String? {
        for (i, arg) in raw.enumerated() {
            if names.contains(arg), i + 1 < raw.count {
                return raw[i + 1]
            }
            for name in names {
                if arg.hasPrefix("\(name)=") {
                    return String(arg.dropFirst(name.count + 1))
                }
            }
        }
        return nil
    }

    func values(for names: String...) -> [String] {
        var result: [String] = []
        var i = 0
        while i < raw.count {
            let arg = raw[i]
            if names.contains(arg), i + 1 < raw.count {
                result.append(raw[i + 1])
                i += 2
                continue
            }
            for name in names {
                if arg.hasPrefix("\(name)=") {
                    result.append(String(arg.dropFirst(name.count + 1)))
                }
            }
            i += 1
        }
        return result
    }

    func positionalArguments(skippingValueFlags: Set<String> = []) -> [String] {
        var result: [String] = []
        var i = 0
        while i < raw.count {
            let arg = raw[i]
            if skippingValueFlags.contains(arg) {
                i += 2
                continue
            }
            if arg.hasPrefix("-") {
                i += 1
                continue
            }
            result.append(arg)
            i += 1
        }
        return result
    }
}

// MARK: - CLI Main

final class AsrClonerCLIApp {
    let discovery = DiskDiscoveryService()
    let preflight = PreflightChecker()
    let permissions = PermissionService()
    let engine = CloneEngine()
    let store = TaskStore()
    let scheduler = SchedulerService()

    func run(arguments: [String]) -> Int32 {
        var args = Array(arguments.dropFirst())
        // Parse optional global `--lang <code>` before dispatching subcommand
        if let langIdx = args.firstIndex(where: { $0 == "--lang" || $0.hasPrefix("--lang=") }) {
            let arg = args[langIdx]
            if arg.hasPrefix("--lang=") {
                let code = String(arg.dropFirst("--lang=".count))
                if let parsed = AppLanguage.fromCode(code) { L10n.shared.language = parsed }
                args.remove(at: langIdx)
            } else if langIdx + 1 < args.count {
                if let parsed = AppLanguage.fromCode(args[langIdx + 1]) { L10n.shared.language = parsed }
                args.removeSubrange(langIdx...(langIdx + 1))
            }
        }
        guard let subcommand = args.first else {
            printUsage()
            return 0
        }
        let rest = CLIArgs(raw: Array(args.dropFirst()))

        do {
            switch subcommand {
            case "list", "ls":
                return try handleList(rest)
            case "permissions", "perm", "fda", "doctor", "check-tools":
                return handlePermissions(rest)
            case "snapshots", "snap":
                return try handleSnapshots(rest)
            case "check-boot", "boot":
                return try handleCheckBoot(rest)
            case "preflight", "check":
                return try handlePreflight(rest)
            case "clone":
                return try handleClone(rest)
            case "task", "tasks":
                return try handleTask(rest)
            case "schedule":
                return try handleSchedule(rest)
            case "helper":
                return try handleHelper(rest)
            case "helper-daemon":
                return try handleHelperDaemon()
            case "run-job-file":
                return try handleRunJobFile(rest)
            case "version", "-v", "--version":
                print("asrcloner \(AsrClonerVersion.current) (macOS ASR Bootable Cloner Engine)")
                return 0
            case "help", "-h", "--help":
                printUsage()
                return 0
            default:
                fputs(TermStyle.red("未知子命令: \(subcommand)\n"), stderr)
                printUsage()
                return 2
            }
        } catch {
            fputs(TermStyle.red("错误: \(error.localizedDescription)\n"), stderr)
            return 1
        }
    }

    // MARK: - Subcommand: permissions

    private func handlePermissions(_ args: CLIArgs) -> Int32 {
        let report = permissions.inspectPermissions()

        if args.hasFlag("--open-settings") {
            _ = try? SystemCommandRunner.run("/usr/bin/open", arguments: [report.systemSettingsURL])
            print(TermStyle.green("已打开 macOS 系统设置 → 完全磁盘访问权限页面。"))
            return 0
        }

        if args.hasFlag("--json") {
            printJSON(report)
            return report.fullDiskAccess == .denied ? 1 : 0
        }

        print(TermStyle.bold("AsrCloner 权限与系统依赖检测"))
        print(String(repeating: "─", count: 68))

        let fdaDisplay: String
        switch report.fullDiskAccess {
        case .granted: fdaDisplay = TermStyle.green("✓ 已授予")
        case .denied: fdaDisplay = TermStyle.red("✗ 未授予 (必需)")
        case .unknown: fdaDisplay = TermStyle.yellow("? 无法自动确认")
        }

        func yesNo(_ ok: Bool, yes: String = "✓ 就绪", no: String = "✗ 缺失") -> String {
            ok ? TermStyle.green(yes) : TermStyle.red(no)
        }

        print("  完全磁盘访问权限 (FDA):  \(fdaDisplay)")
        if let probed = report.probedPath {
            print("    检测探针: \(TermStyle.dim(probed))")
        }
        print("  当前进程 Root 权限:      \(report.isRunningAsRoot ? TermStyle.green("✓ root (euid=0)") : TermStyle.yellow("普通用户（执行克隆时需 sudo 或 GUI 授权）"))")
        print("")
        print(TermStyle.bold("  系统命令支持检测 (\(report.availableToolCount)/\(report.toolChecks.count)):"))
        for tool in report.toolChecks {
            let paddedPath = tool.path.padding(toLength: 22, withPad: " ", startingAt: 0)
            let tag = tool.required ? "[核心]" : "[扩展]"
            let status = yesNo(tool.available, yes: "✓ 支持", no: "✗ 缺失")
            print("    \(paddedPath) \(status)  \(TermStyle.dim(tag)) \(tool.localizedPurpose)")
        }
        print("")
        print("  防休眠保护 (IOKit+caff): \(yesNo(report.powerStatus.caffeinateAvailable, yes: "✓ 就绪（无需额外隐私授权）", no: "⚠ 仅 IOKit 可用"))")
        print("  供电状态:                \(report.powerStatus.isOnACPower ? TermStyle.green(report.powerStatus.summaryText) : TermStyle.yellow(report.powerStatus.summaryText))")
        if report.powerStatus.isLowPowerMode {
            print("  低电量模式:              \(TermStyle.yellow("⚠ 已开启（建议克隆时关闭）"))")
        }
        if let helper = report.helperBinaryPath {
            print("  asrcloner 辅助引擎:        \(TermStyle.green("✓ \(helper)"))")
        }
        if let daemonPing = PrivilegedHelperClient().ping() {
            print("  Root 守护服务 (Daemon):  \(TermStyle.green("✓ 已运行 (PID \(daemonPing.pid), v\(daemonPing.version), FDA: \(daemonPing.daemonFullDiskAccess.displayName))"))")
        } else {
            print("  Root 守护服务 (Daemon):  \(TermStyle.dim("未安装（可运行 asrcloner helper install 或在 UI 中一键授权）"))")
        }

        if report.fullDiskAccess == .denied {
            print("")
            print(TermStyle.yellow("修复指引："))
            print("  1. 运行 `asrcloner permissions --open-settings` 打开「系统设置 → 隐私与安全性 → 完全磁盘访问权限」")
            print("  2. 在列表中开启当前终端应用（如 Terminal / iTerm2）或 AsrCloner.app 的开关")
            print("  3. 若是通过 launchd 后台定时运行，还需将 asrcloner 可执行文件加入完全磁盘访问权限列表")
            return 1
        }
        return 0
    }

    // MARK: - Subcommand: list

    private func handleList(_ args: CLIArgs) throws -> Int32 {
        let includeAll = args.hasFlag("--all", "-a")
        let asJSON = args.hasFlag("--json")
        let containers = try discovery.discoverContainers(includeSpecialVolumes: includeAll)

        if asJSON {
            printJSON(containers)
            return 0
        }

        print(TermStyle.bold("AsrCloner 磁盘与 APFS 卷列表"))
        print(String(repeating: "─", count: 78))

        for container in containers {
            let bootTag = (container.hasPreboot && container.hasRecovery) ? TermStyle.green("[支持引导]") : TermStyle.dim("[无引导卷]")
            let storeText = container.physicalStore.map { "物理分区 \($0)" } ?? ""
            print("\(TermStyle.cyan(container.containerReference)) \(storeText) · 总计 \(ByteFormatter.string(fromBytes: container.capacityCeiling)) · 可用 \(ByteFormatter.string(fromBytes: container.capacityFree)) \(bootTag)")

            if container.volumes.isEmpty {
                print("  " + TermStyle.dim("(无用户卷)"))
                continue
            }

            for vol in container.volumes {
                var badges: [String] = []
                if vol.isCurrentBootVolume { badges.append(TermStyle.green("★ 当前启动盘")) }
                if vol.isVolumeGroup { badges.append(TermStyle.cyan("System+Data 卷组")) }
                if !vol.isInternal { badges.append(TermStyle.yellow("外置")) }
                if vol.isEncrypted { badges.append(vol.isLocked ? TermStyle.red("已锁定加密") : TermStyle.dim("FileVault")) }

                let mp = vol.mountPoint ?? "(未挂载)"
                let used = ByteFormatter.string(fromBytes: vol.usedBytes)
                print("  • \(TermStyle.bold(vol.name)) [\(vol.deviceIdentifier)]  已用 \(used)  挂载点: \(mp)  \(badges.joined(separator: " "))")
                if let dataDev = vol.pairedDataDeviceIdentifier, let dataName = vol.pairedDataVolumeName {
                    print("      └─ 数据卷: \(dataName) [\(dataDev)]")
                }
            }
            print("")
        }

        return 0
    }

    // MARK: - Subcommand: snapshots

    private func handleSnapshots(_ args: CLIArgs) throws -> Int32 {
        let asJSON = args.hasFlag("--json")

        if args.hasFlag("--create") {
            let out = try discovery.createLocalSnapshot()
            print(TermStyle.green("已创建本地快照: \(out)"))
            return 0
        }

        if let mountSnap = args.value(for: "--mount-ro") {
            let target = args.positionalArguments(skippingValueFlags: ["--mount-ro", "--mount-point"]).first ?? "/System/Volumes/Data"
            let mountPoint = args.value(for: "--mount-point") ?? DiskDiscoveryService.suggestedSnapshotMountPoint(for: mountSnap)
            let mounted = try discovery.mountSnapshotReadOnly(volumeDevice: target, snapshotName: mountSnap, mountPoint: mountPoint)
            print(TermStyle.green("已只读挂载快照到: \(mounted)"))
            return 0
        }

        if let unmountPath = args.value(for: "--unmount") {
            let unmounted = try discovery.unmountSnapshot(mountPoint: unmountPath)
            print(TermStyle.green("已卸载只读快照目录: \(unmounted)"))
            return 0
        }

        let pos = args.positionalArguments(skippingValueFlags: ["--delete"])
        let target = pos.first ?? "/"

        if let toDelete = args.value(for: "--delete") {
            if !CloneEngine.isRunningAsRoot {
                fputs(TermStyle.yellow("提示: 删除 APFS 快照通常需要管理员权限，请使用 sudo asrcloner snapshots \(target) --delete \(toDelete)\n"), stderr)
            }
            let out = try discovery.deleteSnapshot(volumeDevice: target, snapshotUUIDOrName: toDelete)
            print(TermStyle.green("已删除快照 \(toDelete)"))
            if !out.isEmpty { print(out) }
            return 0
        }

        let snaps = try discovery.listSnapshots(for: target)
        if asJSON {
            printJSON(snaps)
            return 0
        }

        print(TermStyle.bold("卷 \(target) 的 APFS 快照 (\(snaps.count))"))
        print(String(repeating: "─", count: 78))
        if snaps.isEmpty {
            print(TermStyle.dim("未找到 APFS 快照。"))
            return 0
        }
        for s in snaps {
            var flags: [String] = []
            if s.isSystemOSUpdateSnapshot { flags.append(TermStyle.cyan("SSV系统快照")) }
            if s.isTimeMachineLocalSnapshot { flags.append(TermStyle.green("本地快照")) }
            if s.purgeable { flags.append(TermStyle.dim("可清除")) }
            print("• \(TermStyle.bold(s.name))")
            print("  UUID: \(s.uuid)  XID: \(s.xid)  \(flags.joined(separator: " "))")
        }
        return 0
    }

    // MARK: - Subcommand: check-boot

    private func handleCheckBoot(_ args: CLIArgs) throws -> Int32 {
        let pos = args.positionalArguments()
        let target = pos.first ?? "/"
        let report = try discovery.checkBootability(for: target)

        if args.hasFlag("--json") {
            printJSON(report)
            return report.isBootableStructure ? 0 : 1
        }

        print(TermStyle.bold("可启动性检查: \(report.volumeName) (\(report.deviceIdentifier))"))
        print(String(repeating: "─", count: 64))
        func mark(_ ok: Bool) -> String { ok ? TermStyle.green("✓ 通过") : TermStyle.red("✗ 缺失") }
        print("  APFS 文件系统:    \(mark(report.isAPFS))")
        print("  System 角色卷:    \(mark(report.hasSystemRole))")
        print("  配对 Data 卷:     \(mark(report.hasPairedDataVolume))")
        print("  Preboot 引导卷:   \(mark(report.hasPrebootVolume))")
        print("  Recovery 恢复卷:  \(mark(report.hasRecoveryVolume))")
        print("")
        print("结论: " + (report.isBootableStructure ? TermStyle.green("具备完整 macOS 可启动卷组结构") : TermStyle.yellow("暂不具备完整可启动结构")))
        for note in report.notes {
            print("  • \(note)")
        }
        return report.isBootableStructure ? 0 : 1
    }

    // MARK: - Subcommand: preflight

    private func handlePreflight(_ args: CLIArgs) throws -> Int32 {
        guard let source = args.value(for: "--source", "-s"),
              let target = args.value(for: "--target", "-t") else {
            fputs(TermStyle.red("请提供 --source 与 --target 参数。\n"), stderr)
            return 2
        }

        let mode = parseMode(args.value(for: "--mode", "-m"))
        let options = parseOptions(args)

        let volumes = (try? discovery.discoverAllVolumes(includeSpecialVolumes: true)) ?? []
        let srcVol = try? discovery.resolveVolume(reference: source, from: volumes)
        let tgtVol = try? discovery.resolveVolume(reference: target, from: volumes)
        let srcSnaps = (mode == .snapshotRestore || mode == .snapshotDelta)
            ? (try? discovery.listSnapshots(for: srcVol?.preferredASRSourcePath ?? source))
            : nil
        let tgtSnaps = (mode == .snapshotDelta)
            ? (try? discovery.listSnapshots(for: tgtVol?.preferredASRTargetPath ?? target))
            : nil

        let report = preflight.evaluate(
            sourceRef: source,
            targetRef: target,
            mode: mode,
            options: options,
            knownVolumes: volumes,
            sourceSnapshots: srcSnaps,
            targetSnapshots: tgtSnaps
        )

        if args.hasFlag("--json") {
            printJSON(report)
            return report.canProceed ? 0 : 1
        }

        printPreflightReport(report, mode: mode)
        return report.canProceed ? 0 : 1
    }

    // MARK: - Subcommand: clone

    private func handleClone(_ args: CLIArgs) throws -> Int32 {
        guard let source = args.value(for: "--source", "-s"),
              let target = args.value(for: "--target", "-t") else {
            fputs(TermStyle.red("请提供 --source 与 --target 参数。示例:\n  sudo asrcloner clone --source / --target /Volumes/Backup --dry-run\n"), stderr)
            return 2
        }

        let mode = parseMode(args.value(for: "--mode", "-m"))
        let options = parseOptions(args)
        let dryRun = args.hasFlag("--dry-run", "-n")
        let assumeYes = args.hasFlag("--yes", "-y")
        let progressFile = args.value(for: "--progress-file")

        let report = preflight.evaluate(sourceRef: source, targetRef: target, mode: mode, options: options)
        printPreflightReport(report, mode: mode)

        if report.hasBlockers {
            fputs(TermStyle.red("\n安全预检未通过，已中止克隆。\n"), stderr)
            return 1
        }

        if !dryRun && !CloneEngine.isRunningAsRoot {
            fputs(TermStyle.yellow("\n提示: 执行真实克隆（asr / rsync 系统文件）需要 root 权限。\n请使用 sudo 重新运行：\n  sudo \(CommandLine.arguments.map { CommandSpec.shellEscape($0) }.joined(separator: " "))\n"), stderr)
            return 1
        }

        if !dryRun && !assumeYes && mode.erasesTarget {
            print("")
            print(TermStyle.red("⚠️  危险操作确认：即将抹掉目标卷 \(report.targetDescription) 上的全部数据！"))
            print("请输入 ERASE 以继续，或直接回车取消：", terminator: "")
            fflush(stdout)
            let input = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard input == "ERASE" else {
                print(TermStyle.yellow("已取消操作，未修改任何磁盘。"))
                return 0
            }
        }

        let job = CloneJobSpec(
            taskName: "CLI 克隆任务",
            sourceRef: source,
            targetRef: target,
            mode: mode,
            options: options
        )

        let entry = try engine.execute(job: job, dryRun: dryRun, progressFilePath: progressFile) { progress in
            if TermStyle.isTTY, let pct = progress.percent {
                let bar = TermStyle.progressBar(percent: pct)
                print("\r\(TermStyle.cyan(bar)) \(progress.phase.displayName) · \(progress.message)", terminator: "")
                fflush(stdout)
            } else {
                print("[\(progress.phase.displayName)] \(progress.message)")
            }
        }

        if TermStyle.isTTY { print("") }
        try? store.appendHistory(entry)

        if entry.status == .succeeded {
            print(TermStyle.green("\n✓ 任务成功完成（耗时 \(ByteFormatter.durationString(from: entry.durationSeconds))）"))
            return 0
        } else {
            fputs(TermStyle.red("\n✗ 任务未成功（状态: \(entry.status.rawValue)，退出码: \(entry.exitCode)）\n"), stderr)
            return entry.exitCode == 0 ? 1 : entry.exitCode
        }
    }

    // MARK: - Subcommand: task

    private func handleTask(_ args: CLIArgs) throws -> Int32 {
        let action = args.raw.first ?? "list"
        let rest = CLIArgs(raw: Array(args.raw.dropFirst()))

        switch action {
        case "list", "ls":
            let tasks = store.loadTasks()
            if rest.hasFlag("--json") {
                printJSON(tasks)
                return 0
            }
            if tasks.isEmpty {
                print(TermStyle.dim("暂无已保存的备份任务。可用 `asrcloner task add ...` 或在 AsrCloner 应用中创建。"))
                return 0
            }
            print(TermStyle.bold("已保存任务 (\(tasks.count))"))
            print(String(repeating: "─", count: 78))
            for t in tasks {
                let sched = scheduler.isScheduled(taskID: t.id) ? TermStyle.green("已启用定时(\(t.schedule.summaryText))") : TermStyle.dim(t.schedule.summaryText)
                print("• \(TermStyle.bold(t.name))  ID: \(t.id.uuidString)")
                print("  模式: \(t.mode.title)  源: \(t.sourceRef) -> 目标: \(t.targetRef)")
                print("  计划: \(sched)  上次状态: \(t.lastStatus.rawValue)")
            }
            return 0

        case "add":
            guard let name = rest.value(for: "--name"),
                  let source = rest.value(for: "--source", "-s"),
                  let target = rest.value(for: "--target", "-t") else {
                fputs(TermStyle.red("用法: asrcloner task add --name <名称> --source <源> --target <目标> [--mode bootable|snapshot|delta|sync]\n"), stderr)
                return 2
            }
            let mode = parseMode(rest.value(for: "--mode", "-m"))
            let options = parseOptions(rest)
            let task = CloneTask(
                name: name,
                sourceRef: source,
                sourceDisplayName: source,
                targetRef: target,
                targetDisplayName: target,
                mode: mode,
                options: options
            )
            try store.upsertTask(task)
            print(TermStyle.green("已创建任务: \(task.name) (\(task.id.uuidString))"))
            return 0

        case "remove", "rm", "delete":
            guard let idOrName = rest.raw.first else {
                fputs(TermStyle.red("请提供要删除的任务 ID 或名称。\n"), stderr)
                return 2
            }
            let tasks = store.loadTasks()
            guard let target = tasks.first(where: { $0.id.uuidString.caseInsensitiveCompare(idOrName) == .orderedSame || $0.name == idOrName }) else {
                fputs(TermStyle.red("未找到任务: \(idOrName)\n"), stderr)
                return 1
            }
            scheduler.removeSchedule(for: target.id)
            try store.deleteTask(id: target.id)
            print(TermStyle.green("已删除任务: \(target.name)"))
            return 0

        case "run":
            guard let idOrName = rest.raw.first else {
                fputs(TermStyle.red("请提供要运行的任务 ID 或名称。\n"), stderr)
                return 2
            }
            var tasks = store.loadTasks()
            guard let idx = tasks.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(idOrName) == .orderedSame || $0.name == idOrName }) else {
                fputs(TermStyle.red("未找到任务: \(idOrName)\n"), stderr)
                return 1
            }
            var task = tasks[idx]
            let dryRun = rest.hasFlag("--dry-run", "-n")
            let assumeYes = rest.hasFlag("--yes", "-y")

            if !dryRun && !CloneEngine.isRunningAsRoot {
                fputs(TermStyle.yellow("请使用 sudo asrcloner task run \(task.id.uuidString) 运行真实克隆任务，或添加 --dry-run 预览。\n"), stderr)
                return 1
            }
            if !dryRun && !assumeYes && task.mode.erasesTarget {
                print(TermStyle.red("⚠️  即将抹掉目标卷 \(task.targetRef)！请输入 ERASE 确认："), terminator: "")
                fflush(stdout)
                guard readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) == "ERASE" else {
                    print("已取消。")
                    return 0
                }
            }

            let job = CloneJobSpec(
                taskID: task.id,
                taskName: task.name,
                sourceRef: task.sourceRef,
                targetRef: task.targetRef,
                mode: task.mode,
                options: task.options
            )
            let entry = try engine.execute(job: job, dryRun: dryRun) { progress in
                print("[\(progress.phase.displayName)] \(progress.message)")
            }
            try? store.appendHistory(entry)
            if !dryRun {
                task.lastRunDate = entry.finishedAt
                task.lastStatus = entry.status
                tasks[idx] = task
                try? store.saveTasks(tasks)
            }
            return entry.status == .succeeded ? 0 : 1

        default:
            fputs(TermStyle.red("未知 task 子命令: \(action)\n"), stderr)
            return 2
        }
    }

    // MARK: - Subcommand: schedule

    private func handleSchedule(_ args: CLIArgs) throws -> Int32 {
        let action = args.raw.first ?? "status"
        let rest = Array(args.raw.dropFirst())
        guard let idOrName = rest.first else {
            fputs(TermStyle.red("用法: asrcloner schedule <preview|install|remove|status> <task-id-or-name>\n"), stderr)
            return 2
        }

        let tasks = store.loadTasks()
        guard let task = tasks.first(where: { $0.id.uuidString.caseInsensitiveCompare(idOrName) == .orderedSame || $0.name == idOrName }) else {
            fputs(TermStyle.red("未找到任务: \(idOrName)\n"), stderr)
            return 1
        }

        let cliPath = CloneEngine.locateHelperBinary() ?? CommandLine.arguments[0]

        switch action {
        case "preview":
            let xml = try scheduler.generatePlistXML(task: task, cliPath: cliPath)
            print(xml)
            return 0
        case "install":
            guard task.schedule.frequency != .manual else {
                fputs(TermStyle.yellow("该任务当前为「仅手动运行」，请先在应用或配置中设置定时频率。\n"), stderr)
                return 1
            }
            let url = try scheduler.installSchedule(for: task, cliPath: cliPath)
            print(TermStyle.green("已安装 launchd 定时配置: \(url.path)"))
            return 0
        case "remove":
            scheduler.removeSchedule(for: task.id)
            print(TermStyle.green("已移除定时任务: \(task.name)"))
            return 0
        case "status":
            let active = scheduler.isScheduled(taskID: task.id)
            print("\(task.name): \(active ? TermStyle.green("已启用") : TermStyle.dim("未启用")) (\(task.schedule.summaryText))")
            return 0
        default:
            fputs(TermStyle.red("未知 schedule 子命令: \(action)\n"), stderr)
            return 2
        }
    }

    // MARK: - Subcommand: helper & helper-daemon (Root LaunchDaemon)

    private func handleHelper(_ args: CLIArgs) throws -> Int32 {
        let action = args.raw.first ?? "status"
        let installer = PrivilegedHelperInstaller()
        let client = PrivilegedHelperClient()

        switch action {
        case "status":
            if let ping = client.ping() {
                print(TermStyle.green("✓ Root 特权辅助服务运行中"))
                print("  Label:    \(PrivilegedHelperConstants.daemonLabel)")
                print("  PID:      \(ping.pid) (euid=\(ping.euid))")
                print("  版本:     \(ping.version)")
                print("  后台 FDA: \(ping.daemonFullDiskAccess.displayName)")
                print("  程序路径: \(PrivilegedHelperConstants.helperInstallPath)")
                if let jobState = ping.activeJobState, let jobName = ping.activeJobName {
                    let pctText = ping.activeJobPercent.map { String(format: " (%.1f%%)", $0) } ?? ""
                    print("  后台任务: \(jobName) [\(jobState.rawValue)]\(pctText)")
                    if jobState == .running {
                        print("  提示: 运行 `asrcloner helper attach` 可实时接管进度输出。")
                    }
                }
                return 0
            } else {
                print(TermStyle.yellow("Root 特权辅助服务未安装或未运行。"))
                print("运行 `asrcloner helper install` 或在 AsrCloner 应用中点击「授权 Root 辅助服务」即可安装。")
                return 1
            }

        case "attach":
            print(TermStyle.cyan("正在连接到后台 Root 辅助服务..."))
            let entry = try client.attachActiveClone(
                onInitialRecord: { rec in
                    print(TermStyle.bold("已接管后台任务: \(rec.job.taskName) (\(rec.job.mode.title))"))
                    for line in rec.recentLogs.suffix(15) {
                        print("  " + TermStyle.dim(line))
                    }
                },
                onProgress: { progress in
                    if TermStyle.isTTY, let pct = progress.percent {
                        let bar = TermStyle.progressBar(percent: pct)
                        print("\r\(TermStyle.cyan(bar)) \(progress.phase.displayName) · \(progress.message)", terminator: "")
                        fflush(stdout)
                    } else {
                        print("[\(progress.phase.displayName)] \(progress.message)")
                    }
                }
            )
            if TermStyle.isTTY { print("") }
            try? store.appendHistory(entry)
            if let reqID = client.getActiveJobRecord()?.requestID {
                client.clearFinishedJob(requestID: reqID)
            }
            if entry.status == .succeeded {
                print(TermStyle.green("✓ 后台任务已成功完成（耗时 \(ByteFormatter.durationString(from: entry.durationSeconds))）"))
                return 0
            } else {
                fputs(TermStyle.red("✗ 后台任务结束（状态: \(entry.status.rawValue)，退出码: \(entry.exitCode)）\n"), stderr)
                return entry.exitCode == 0 ? 1 : entry.exitCode
            }

        case "install":
            let sourcePath = CloneEngine.locateHelperBinary() ?? CommandLine.arguments[0]
            try installer.install(sourceBinaryPath: sourcePath)
            print(TermStyle.green("✓ 已安装并启动 Root 特权辅助服务 (\(PrivilegedHelperConstants.daemonLabel))"))
            print("  后续执行克隆、删除快照或定时备份无需重复输入管理员密码。")
            return 0

        case "uninstall", "remove":
            try installer.uninstall()
            print(TermStyle.green("✓ 已停止并卸载 Root 特权辅助服务 (\(PrivilegedHelperConstants.daemonLabel))"))
            return 0

        default:
            fputs(TermStyle.red("用法: asrcloner helper <status|attach|install|uninstall>\n"), stderr)
            return 2
        }
    }

    private func handleHelperDaemon() throws -> Int32 {
        let server = PrivilegedHelperServer()
        try server.runForever()
        return 0
    }

    // MARK: - Subcommand: run-job-file (Privileged GUI Helper Bridge)

    private func handleRunJobFile(_ args: CLIArgs) throws -> Int32 {
        guard let jobFilePath = args.raw.first else {
            fputs("Missing job file path\n", stderr)
            return 2
        }
        let progressFile = args.value(for: "--progress-file")
        let resultFile = args.value(for: "--result-file")

        let data = try Data(contentsOf: URL(fileURLWithPath: jobFilePath))
        let job = try JSONDecoder().decode(CloneJobSpec.self, from: data)

        let entry = try engine.execute(job: job, dryRun: false, progressFilePath: progressFile)

        if let resPath = resultFile {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            if let encoded = try? encoder.encode(entry) {
                try? encoded.write(to: URL(fileURLWithPath: resPath))
            }
        }

        return entry.status == .succeeded ? 0 : (entry.exitCode == 0 ? 1 : entry.exitCode)
    }

    // MARK: - Helpers

    private func parseMode(_ raw: String?) -> CloneMode {
        guard let val = raw?.lowercased() else { return .bootableFull }
        return CloneMode(rawValue: val) ?? .bootableFull
    }

    private func parseOptions(_ args: CLIArgs) -> CloneOptions {
        var opts = CloneOptions()
        opts.verifyChecksum = !args.hasFlag("--no-verify", "--noverify")
        opts.useSHA256 = args.hasFlag("--sha256", "--SHA256")
        opts.useReplication = !args.hasFlag("--use-inverter")
        opts.autoCreateSnapshot = args.hasFlag("--auto-snapshot")
        opts.toSnapshot = args.value(for: "--to-snapshot", "--toSnapshot")
        opts.fromSnapshot = args.value(for: "--from-snapshot", "--fromSnapshot")
        if let bc = args.value(for: "--buffers"), let n = Int(bc) {
            opts.bufferCount = n
        }
        if let bs = args.value(for: "--buffer-size"), let mb = Int(bs) {
            opts.bufferSizeMB = mb
        }
        opts.preventSleep = !args.hasFlag("--allow-sleep")
        opts.rsyncDeleteExtraneous = !args.hasFlag("--no-delete")
        opts.ignoreFullDiskAccessCheck = args.hasFlag("--ignore-fda")
        if let afterRaw = args.value(for: "--after"), let after = PostRunAction.fromCLIArg(afterRaw) {
            opts.postRunAction = after
        }
        let excludes = args.values(for: "--exclude")
        if !excludes.isEmpty {
            opts.rsyncExcludes.append(contentsOf: excludes)
        }
        return opts
    }

    private func printPreflightReport(_ report: PreflightReport, mode: CloneMode) {
        print(TermStyle.bold("安全预检报告 — \(mode.title)"))
        print(String(repeating: "─", count: 78))
        print("  源卷:   \(report.sourceDescription)")
        print("  目标卷: \(report.targetDescription)")
        print("")
        print(TermStyle.bold("将执行的底层命令:"))
        for cmd in report.plannedCommands {
            print("  $ \(TermStyle.cyan(cmd))")
        }
        print("")
        print(TermStyle.bold("预检项 (\(report.issues.count)):"))
        for issue in report.issues {
            let icon: String
            switch issue.severity {
            case .info: icon = TermStyle.green("✓ [INFO]")
            case .warning: icon = TermStyle.yellow("⚠ [WARN]")
            case .blocker: icon = TermStyle.red("✗ [BLOCK]")
            }
            print("  \(icon) \(TermStyle.bold(issue.title))")
            print("           \(issue.detail)")
        }
    }

    private func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    private func printUsage() {
        print("""
        \(TermStyle.bold("AsrCloner")) \(AsrClonerVersion.current) — 基于 macOS /usr/sbin/asr 的开源可启动克隆工具

        \(TermStyle.bold("用法:"))
          asrcloner list [--all] [--json]
              列出所有 APFS 容器、macOS 系统+数据卷组与独立卷

          asrcloner permissions | doctor [--open-settings] [--json]
              检测完全磁盘访问权限 (Full Disk Access)、Root 权限与全部 10 项 macOS 系统命令支持情况

          asrcloner snapshots [volume] [--create] [--mount-ro <name>] [--unmount <path>] [--delete <name|uuid>] [--json]
              查看、创建（tmutil）、只读挂载浏览、卸载或删除指定卷的 APFS 快照

          asrcloner check-boot [volume] [--json]
              检查目标卷是否具备完整可启动结构（APFS + System/Data + Preboot + Recovery）

          asrcloner preflight --source <src> --target <tgt> [--mode bootable|snapshot|delta|sync] [options]
              执行容量与防误删安全预检，并打印将要调用的完整 asr/rsync 命令

          sudo asrcloner clone --source <src> --target <tgt> [options]
              执行克隆任务（支持 --dry-run 安全预览）
              常用选项:
                --mode <bootable|snapshot|delta|sync>   克隆模式（默认 bootable）
                --to-snapshot <name|uuid>               指定目标 APFS 快照
                --from-snapshot <name|uuid>             快照增量模式的基准快照
                --no-verify                             跳过 asr 校验（不建议）
                --sha256                                强制 SHA-256 校验
                --auto-snapshot                         克隆前自动创建本地快照
                --buffers <n> --buffer-size <MB>        自定义 asr 缓冲区
                --dry-run                               仅预检与打印命令，不写入磁盘
                --after <none|eject|sleep|eject-sleep>  克隆成功后的自动动作（推出目标卷 / 休眠）
                --ignore-fda                            忽略完全磁盘访问权限阻塞（仅限恢复模式等特殊环境）
                --yes                                   跳过交互式抹盘确认（用于自动化脚本）

          asrcloner task <list|add|remove|run> ...
              管理与运行与图形界面共享的已保存任务

          asrcloner schedule <preview|install|remove|status> <task-id-or-name>
              预览或安装/移除 macOS launchd 定时备份配置

          asrcloner helper <status|attach|install|uninstall>
              查看状态、断线重连后台运行中的克隆、或一键安装/卸载 Root 特权辅助服务 (LaunchDaemon)

        全局选项:
          --lang <en|zh|zh-Hant|ja|ko|de|fr|es|it|nl|system>  切换输出语言（也可通过 ASRCLONER_LANG 环境变量指定）
        """)
    }
}

let app = AsrClonerCLIApp()
exit(app.run(arguments: CommandLine.arguments))
