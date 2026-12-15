import XCTest
@testable import AsrClonerCore

final class AsrClonerCoreTests: XCTestCase {
    private var previousLanguage: AppLanguage = .system

    override func setUp() {
        super.setUp()
        previousLanguage = L10n.shared.language
        L10n.shared.language = .zh
    }

    override func tearDown() {
        L10n.shared.language = previousLanguage
        super.tearDown()
    }

    func testASRBootableFullCommandGeneration() {
        var opts = CloneOptions()
        opts.verifyChecksum = true
        opts.useSHA256 = true
        opts.useReplication = true
        opts.bufferCount = 4
        opts.bufferSizeMB = 16

        let cmds = ASRCommandBuilder.buildCommands(
            sourcePath: "/",
            targetPath: "/Volumes/Backup HD",
            mode: .bootableFull,
            options: opts
        )

        XCTAssertEqual(cmds.count, 1)
        let cmd = cmds[0]
        XCTAssertEqual(cmd.executable, "/usr/sbin/asr")
        XCTAssertTrue(cmd.requiresRoot)
        XCTAssertTrue(cmd.arguments.contains("restore"))
        XCTAssertTrue(cmd.arguments.contains("--erase"))
        XCTAssertTrue(cmd.arguments.contains("--noprompt"))
        XCTAssertTrue(cmd.arguments.contains("--puppetstrings"))
        XCTAssertTrue(cmd.arguments.contains("--useReplication"))
        XCTAssertTrue(cmd.arguments.contains("--SHA256"))
        XCTAssertTrue(cmd.arguments.contains("--buffers"))
        XCTAssertTrue(cmd.arguments.contains("4"))
        XCTAssertTrue(cmd.arguments.contains("16m"))
        XCTAssertTrue(cmd.shellEscapedCommand.contains("'/Volumes/Backup HD'"))
    }

    func testASRSnapshotDeltaCommandGeneration() {
        var opts = CloneOptions()
        opts.fromSnapshot = "com.apple.TimeMachine.2026-01-01"
        opts.toSnapshot = "com.apple.TimeMachine.2026-01-02"
        opts.verifyChecksum = false

        let cmds = ASRCommandBuilder.buildCommands(
            sourcePath: "/",
            targetPath: "/Volumes/Clone",
            mode: .snapshotDelta,
            options: opts
        )

        XCTAssertEqual(cmds.count, 1)
        let args = cmds[0].arguments
        XCTAssertTrue(args.contains("--fromSnapshot"))
        XCTAssertTrue(args.contains("com.apple.TimeMachine.2026-01-01"))
        XCTAssertTrue(args.contains("--toSnapshot"))
        XCTAssertTrue(args.contains("com.apple.TimeMachine.2026-01-02"))
        XCTAssertTrue(args.contains("--noverify"))
    }

    func testASROutputParserPuppetstringsAndDots() {
        let parser = ASROutputParser()

        // 1. Setup phase (0% ~ 5%) + max==0 division safety
        let pSetup = parser.parse(line: "PSTT\t0\t0\tsetup", mode: .bootableFull)
        XCTAssertEqual(pSetup?.phase, .validating)
        XCTAssertEqual(pSetup?.percent ?? -1, 0.0, accuracy: 0.01)

        let pSetupMid = parser.parse(line: "PINF\t50\t100\tsetup", mode: .bootableFull)
        XCTAssertEqual(pSetupMid?.phase, .validating)
        XCTAssertEqual(pSetupMid?.percent ?? -1, 2.5, accuracy: 0.01)

        // 2. Replicate phase (5% ~ 95%) with tabs, spaces, and no-space PINF36 variant
        let pStart = parser.parse(line: "PSTT\t0\t100\treplicate", mode: .bootableFull)
        XCTAssertEqual(pStart?.phase, .copying)
        XCTAssertEqual(pStart?.percent ?? -1, 5.0, accuracy: 0.01)
        XCTAssertTrue(pStart?.message.contains("正在复制 APFS 卷") == true)

        let p36 = parser.parse(line: "PINF\t36\t100\treplicate", mode: .bootableFull)
        XCTAssertEqual(p36?.phase, .copying)
        XCTAssertEqual(p36?.percent ?? -1, 37.4, accuracy: 0.01)
        XCTAssertEqual(p36?.message, "正在复制 APFS 卷 (36%)")

        // No whitespace between PINF and number + arbitrary max (50/200 = 25%)
        let pNoSpace = parser.parse(line: "PINF50   200   replicate", mode: .bootableFull)
        XCTAssertEqual(pNoSpace?.phase, .copying)
        XCTAssertEqual(pNoSpace?.percent ?? -1, 27.5, accuracy: 0.01)
        XCTAssertEqual(pNoSpace?.message, "正在复制 APFS 卷 (25%)")

        let pStop = parser.parse(line: "PSTP\t100\t100\treplicate", mode: .bootableFull)
        XCTAssertEqual(pStop?.phase, .copying)
        XCTAssertEqual(pStop?.percent ?? -1, 95.0, accuracy: 0.01)

        // 3. Verify phase (95% ~ 99%)
        let pVerify = parser.parse(line: "PINF\t50\t100\tverify", mode: .bootableFull)
        XCTAssertEqual(pVerify?.phase, .verifying)
        XCTAssertEqual(pVerify?.percent ?? -1, 97.0, accuracy: 0.01)
        XCTAssertEqual(pVerify?.message, "正在校验目标卷完整性 (50%)")

        // 4. Finalizing phase (99% ~ 100%)
        let pFinish = parser.parse(line: "PSTP\t100\t100\tfinish", mode: .bootableFull)
        XCTAssertEqual(pFinish?.phase, .finalizing)
        XCTAssertEqual(pFinish?.percent ?? -1, 100.0, accuracy: 0.01)

        // 5. XSTA & dot-bar fallback
        let pXsta = parser.parse(line: "XSTA\tverify", mode: .bootableFull)
        XCTAssertEqual(pXsta?.phase, .verifying)

        let pDots = parser.parse(line: "....10....20....30", mode: .bootableFull)
        XCTAssertEqual(pDots?.phase, .verifying)
        XCTAssertEqual(pDots?.percent ?? -1, 96.2, accuracy: 0.05)
    }

    func testPreflightBlocksBootDiskTarget() {
        let bootVol = CloneVolume(
            deviceIdentifier: "disk2s2",
            name: "Macintosh HD",
            mountPoint: "/",
            volumeUUID: "UUID-BOOT",
            containerReference: "disk2",
            physicalStoreDisk: "disk0s2",
            roles: ["System", "Data"],
            isVolumeGroup: true,
            pairedDataDeviceIdentifier: "disk2s1",
            volumeGroupUUID: "GROUP-1",
            usedBytes: 100_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 400_000_000_000,
            isCurrentBootVolume: true,
            hasBootSupportVolumes: true,
            isInternal: true
        )

        let checker = PreflightChecker()
        let report = checker.evaluate(
            sourceRef: "/Volumes/Other",
            targetRef: "/",
            mode: .bootableFull,
            options: CloneOptions(),
            knownVolumes: [bootVol]
        )

        XCTAssertTrue(report.hasBlockers)
        XCTAssertFalse(report.canProceed)
        XCTAssertTrue(report.issues.contains { $0.severity == .blocker && $0.title.contains("启动盘") })
    }

    func testPreflightBlocksInsufficientCapacity() {
        let src = CloneVolume(
            deviceIdentifier: "disk2s2",
            name: "Macintosh HD",
            mountPoint: "/",
            volumeUUID: "UUID-SRC",
            containerReference: "disk2",
            physicalStoreDisk: "disk0s2",
            isVolumeGroup: true,
            volumeGroupUUID: "GROUP-SRC",
            usedBytes: 500_000_000_000,
            capacityBytes: 1_000_000_000_000,
            freeBytes: 500_000_000_000,
            isCurrentBootVolume: true,
            isInternal: true
        )
        let smallTarget = CloneVolume(
            deviceIdentifier: "disk5s1",
            name: "SmallUSB",
            mountPoint: "/Volumes/SmallUSB",
            volumeUUID: "UUID-TGT",
            containerReference: "disk5",
            physicalStoreDisk: "disk4s2",
            usedBytes: 10_000_000_000,
            capacityBytes: 256_000_000_000,
            freeBytes: 246_000_000_000,
            isCurrentBootVolume: false,
            isInternal: false
        )

        let checker = PreflightChecker()
        let report = checker.evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/SmallUSB",
            mode: .bootableFull,
            options: CloneOptions(),
            knownVolumes: [src, smallTarget]
        )

        XCTAssertTrue(report.hasBlockers)
        XCTAssertTrue(report.issues.contains { $0.severity == .blocker && $0.title.contains("空间不足") })
    }

    func testPreflightValidatesDeltaSnapshots() {
        let src = CloneVolume(
            deviceIdentifier: "disk2s2",
            name: "Macintosh HD",
            mountPoint: "/",
            volumeUUID: "UUID-SRC",
            containerReference: "disk2",
            physicalStoreDisk: "disk0s2",
            usedBytes: 100_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 400_000_000_000,
            isCurrentBootVolume: true
        )
        let tgt = CloneVolume(
            deviceIdentifier: "disk5s1",
            name: "CloneSSD",
            mountPoint: "/Volumes/CloneSSD",
            volumeUUID: "UUID-TGT",
            containerReference: "disk5",
            physicalStoreDisk: "disk4s2",
            usedBytes: 90_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 410_000_000_000,
            isCurrentBootVolume: false,
            isInternal: false
        )

        let snap1 = APFSSnapshotInfo(name: "snap-1", uuid: "11111111-1111-1111-1111-111111111111")
        let snap2 = APFSSnapshotInfo(name: "snap-2", uuid: "22222222-2222-2222-2222-222222222222")

        var opts = CloneOptions()
        opts.fromSnapshot = "snap-1"
        opts.toSnapshot = "snap-2"

        let checker = PreflightChecker()

        // Missing snap-1 on target -> blocked
        let blocked = checker.evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/CloneSSD",
            mode: .snapshotDelta,
            options: opts,
            knownVolumes: [src, tgt],
            sourceSnapshots: [snap1, snap2],
            targetSnapshots: []
        )
        XCTAssertTrue(blocked.hasBlockers)

        // Present snap-1 on target -> allowed
        let ok = checker.evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/CloneSSD",
            mode: .snapshotDelta,
            options: opts,
            knownVolumes: [src, tgt],
            sourceSnapshots: [snap1, snap2],
            targetSnapshots: [snap1],
            fullDiskAccessOverride: .granted
        )
        XCTAssertFalse(ok.hasBlockers)
    }

    func testPreflightFullDiskAccessBlockingAndOverride() {
        let src = CloneVolume(
            deviceIdentifier: "disk2s2",
            name: "Macintosh HD",
            mountPoint: "/",
            volumeUUID: "UUID-SRC",
            containerReference: "disk2",
            physicalStoreDisk: "disk0s2",
            usedBytes: 50_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 450_000_000_000,
            isCurrentBootVolume: true
        )
        let tgt = CloneVolume(
            deviceIdentifier: "disk5s1",
            name: "BackupSSD",
            mountPoint: "/Volumes/BackupSSD",
            volumeUUID: "UUID-TGT",
            containerReference: "disk5",
            physicalStoreDisk: "disk4s2",
            usedBytes: 10_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 490_000_000_000,
            isCurrentBootVolume: false,
            isInternal: false
        )

        let checker = PreflightChecker()

        // FDA denied -> blocked by default
        let blocked = checker.evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/BackupSSD",
            mode: .bootableFull,
            options: CloneOptions(),
            knownVolumes: [src, tgt],
            fullDiskAccessOverride: .denied
        )
        XCTAssertTrue(blocked.hasBlockers)
        XCTAssertTrue(blocked.issues.contains { $0.severity == .blocker && $0.title.contains("完全磁盘访问权限") })

        // FDA denied + ignoreFullDiskAccessCheck -> downgraded to warning
        var overrideOpts = CloneOptions()
        overrideOpts.ignoreFullDiskAccessCheck = true
        let downgraded = checker.evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/BackupSSD",
            mode: .bootableFull,
            options: overrideOpts,
            knownVolumes: [src, tgt],
            fullDiskAccessOverride: .denied
        )
        XCTAssertFalse(downgraded.hasBlockers)
        XCTAssertTrue(downgraded.issues.contains { $0.severity == .warning && $0.title.contains("完全磁盘访问权限") })
    }

    func testTaskStoreAndSchedulerPlistGeneration() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("asrcloner-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TaskStore(baseDirectory: tmpDir)
        let task = CloneTask(
            name: "每日系统备份",
            sourceRef: "/",
            targetRef: "/Volumes/BackupSSD",
            mode: .bootableFull,
            schedule: TaskSchedule(frequency: .daily, hour: 3, minute: 30)
        )

        try store.upsertTask(task)
        let loaded = store.loadTasks()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].name, "每日系统备份")

        let scheduler = SchedulerService()
        let xml = try scheduler.generatePlistXML(task: task, cliPath: "/usr/local/bin/asrcloner")
        XCTAssertTrue(xml.contains("com.folderv.asrcloner.task."))
        XCTAssertTrue(xml.contains("<key>StartCalendarInterval</key>"))
        XCTAssertTrue(xml.contains("<integer>3</integer>"))
        XCTAssertTrue(xml.contains("<integer>30</integer>"))
    }

    func testPowerAssertionAndLowBatteryPreflightWarnings() {
        let powerSvc = PowerAssertionService()
        XCTAssertTrue(powerSvc.beginPreventSleep(reason: "AsrCloner Unit Test"))
        XCTAssertTrue(powerSvc.isPreventingSleep)
        powerSvc.endPreventSleep()
        XCTAssertFalse(powerSvc.isPreventingSleep)

        let src = CloneVolume(
            deviceIdentifier: "disk2s2",
            name: "Macintosh HD",
            mountPoint: "/",
            volumeUUID: "UUID-SRC",
            containerReference: "disk2",
            physicalStoreDisk: "disk0s2",
            usedBytes: 50_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 450_000_000_000,
            isCurrentBootVolume: true
        )
        let tgt = CloneVolume(
            deviceIdentifier: "disk5s1",
            name: "BackupSSD",
            mountPoint: "/Volumes/BackupSSD",
            volumeUUID: "UUID-TGT",
            containerReference: "disk5",
            physicalStoreDisk: "disk4s2",
            usedBytes: 10_000_000_000,
            capacityBytes: 500_000_000_000,
            freeBytes: 490_000_000_000,
            isCurrentBootVolume: false,
            isInternal: false
        )

        var opts = CloneOptions()
        opts.preventSleep = false
        let lowBatteryPower = PowerStatus(
            isOnACPower: false,
            hasBattery: true,
            batteryPercent: 18,
            isLowPowerMode: true,
            caffeinateAvailable: true
        )

        let report = PreflightChecker().evaluate(
            sourceRef: "/",
            targetRef: "/Volumes/BackupSSD",
            mode: .bootableFull,
            options: opts,
            knownVolumes: [src, tgt],
            fullDiskAccessOverride: .granted,
            powerStatusOverride: lowBatteryPower
        )

        XCTAssertFalse(report.hasBlockers)
        XCTAssertTrue(report.issues.contains { $0.severity == .warning && $0.title.contains("电池电量过低") })
        XCTAssertTrue(report.issues.contains { $0.severity == .warning && $0.title.contains("低电量模式") })
        XCTAssertTrue(report.issues.contains { $0.severity == .warning && $0.title.contains("防休眠") })
    }

    func testPrivilegedHelperSocketRPCAndPlistGeneration() throws {
        // 1. Validate LaunchDaemon plist generation
        let installer = PrivilegedHelperInstaller()
        let xml = try installer.generateDaemonPlistXML()
        XCTAssertTrue(xml.contains("<string>com.folderv.asrcloner.helper</string>"))
        XCTAssertTrue(xml.contains("<string>helper-daemon</string>"))
        XCTAssertTrue(xml.contains("/Library/PrivilegedHelperTools/com.folderv.asrcloner.helper"))

        // 2. End-to-end Unix Domain Socket RPC test (safe user-space temp socket, no root needed)
        let sockPath = "/tmp/asrcloner-test-\(UUID().uuidString.prefix(8)).sock"
        let jobPath = "/tmp/asrcloner-job-\(UUID().uuidString.prefix(8)).json"
        defer { try? FileManager.default.removeItem(atPath: jobPath) }

        // Pre-write a `.running` job record to simulate a full-Mac reboot/crash mid-clone
        let simulatedCrashRecord = ActiveJobRecord(
            requestID: "req-crash-1",
            job: CloneJobSpec(
                taskName: "崩溃前备份",
                sourceRef: "/Users/test",
                targetRef: "/Volumes/Backup",
                mode: .dataSync,
                options: CloneOptions()
            ),
            state: .running,
            lastProgress: CloneProgress(phase: .copying, percent: 42.0, message: "正在复制")
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(simulatedCrashRecord).write(to: URL(fileURLWithPath: jobPath))

        let server = PrivilegedHelperServer(socketPath: sockPath, activeJobPath: jobPath, allowedUID: getuid())
        defer { server.stop() }

        let serverQueue = DispatchQueue(label: "com.folderv.asrcloner.test.helper")
        serverQueue.async {
            try? server.runForever()
        }

        // Wait up to 2s for server socket to start listening
        let client = PrivilegedHelperClient(socketPath: sockPath)
        var pingResult: HelperPingResponse?
        for _ in 0..<20 {
            if let p = client.ping() {
                pingResult = p
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        XCTAssertNotNil(pingResult)
        XCTAssertEqual(pingResult?.version, AsrClonerVersion.current)
        XCTAssertEqual(pingResult?.pid, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(pingResult?.activeJobState, .interrupted)

        // Verify client can retrieve and clear the interrupted job record
        let recovered = client.getActiveJobRecord()
        XCTAssertEqual(recovered?.state, .interrupted)
        XCTAssertEqual(recovered?.job.taskName, "崩溃前备份")
        XCTAssertEqual(recovered?.lastProgress.percent, 42.0)

        client.clearFinishedJob(requestID: "req-crash-1")
        XCTAssertNil(client.getActiveJobRecord())

        // Verify rsync dataSync command includes --partial for resume support
        let syncCmds = ASRCommandBuilder.buildCommands(
            sourcePath: "/Users/test",
            targetPath: "/Volumes/Backup",
            mode: .dataSync,
            options: CloneOptions()
        )
        XCTAssertTrue(syncCmds.first?.arguments.contains("--partial") == true)

        // 3. Verify server blocks deleting sealed macOS SSV boot snapshot
        XCTAssertThrowsError(
            try client.deleteSnapshot(volumeDevice: "disk2s2", snapshotUUIDOrName: "com.apple.os.update-DEADBEF")
        ) { err in
            XCTAssertTrue(err.localizedDescription.contains("SSV"))
        }
    }

    func testLocalizationCompletenessAcrossFiveLanguages() {
        let masterKeys = Set(AsrClonerTranslations.en.keys)
        XCTAssertGreaterThan(masterKeys.count, 100)

        for lang in AppLanguage.concreteLanguages {
            guard let table = AsrClonerTranslations.tables[lang] else {
                XCTFail("Missing translation table for \(lang.rawValue)")
                continue
            }
            let missing = masterKeys.subtracting(table.keys)
            XCTAssertTrue(missing.isEmpty, "Language \(lang.rawValue) is missing keys: \(missing.sorted())")
            for (k, v) in table {
                XCTAssertFalse(v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty value for \(lang.rawValue).\(k)")
            }
        }

        // Verify macOS locale resolution distinguishes zh-Hant (TW/HK) from zh-Hans (CN)
        XCTAssertEqual(AppLanguage.matchConcreteCode("zh-Hant-TW"), .zhHant)
        XCTAssertEqual(AppLanguage.matchConcreteCode("zh-HK"), .zhHant)
        XCTAssertEqual(AppLanguage.matchConcreteCode("zh-Hans-CN"), .zh)
        XCTAssertEqual(AppLanguage.matchConcreteCode("es-ES"), .es)
        XCTAssertEqual(AppLanguage.matchConcreteCode("it-IT"), .it)
        XCTAssertEqual(AppLanguage.matchConcreteCode("nl-NL"), .nl)

        // Verify live switching changes core models & ASR parser output across all 10 languages
        let expectedReplicate: [AppLanguage: String] = [
            .en: "Replicating APFS volume (36%)",
            .zh: "正在复制 APFS 卷 (36%)",
            .zhHant: "正在複製 APFS 卷宗 (36%)",
            .ja: "APFS ボリュームを複製中 (36%)",
            .ko: "APFS 볼륨 복제 중 (36%)",
            .de: "APFS-Volume wird repliziert (36%)",
            .fr: "Réplication du volume APFS (36%)",
            .es: "Replicando volumen APFS (36%)",
            .it: "Replica del volume APFS (36%)",
            .nl: "APFS-volume repliceren (36%)"
        ]
        for (lang, expected) in expectedReplicate {
            L10n.shared.language = lang
            let parser = ASROutputParser()
            let prog = parser.parse(line: "PINF\t36\t100\treplicate", mode: .bootableFull)
            XCTAssertEqual(prog?.message, expected)
            XCTAssertFalse(CloneMode.bootableFull.title.isEmpty)
        }
    }

    func testSystemCommandAvailabilityChecksAllTenTools() {
        XCTAssertEqual(AsrClonerVersion.current, "1.0.1")
        let report = PermissionService().inspectPermissions()
        XCTAssertEqual(report.toolChecks.count, 10)
        let ids = Set(report.toolChecks.map { $0.id })
        XCTAssertEqual(ids, ["asr", "diskutil", "rsync", "tmutil", "mount_apfs", "umount", "caffeinate", "pmset", "launchctl", "osascript"])
        XCTAssertTrue(report.allCoreToolsAvailable)
        XCTAssertTrue(report.allToolsAvailable)
    }

    func testDiskFormatSafetyBlocksInternalAndBootDisks() {
        let internalDisk = ExternalDiskCandidate(
            deviceIdentifier: "disk0",
            mediaName: "APPLE SSD",
            busProtocol: "Apple Fabric",
            sizeBytes: 1_000_000_000_000,
            partitionScheme: "GUID_partition_scheme",
            existingVolumeNames: ["Macintosh HD"],
            isInternal: true,
            isBootDisk: false,
            isRemovable: false
        )
        XCTAssertThrowsError(try DiskFormatService.validateCandidateSafety(internalDisk, volumeName: "AsrBackup")) { err in
            XCTAssertEqual(err as? DiskFormatError, .internalDiskBlocked("disk0"))
        }

        let bootDisk = ExternalDiskCandidate(
            deviceIdentifier: "disk2",
            mediaName: "External Boot SSD",
            busProtocol: "USB",
            sizeBytes: 1_000_000_000_000,
            partitionScheme: "GUID_partition_scheme",
            existingVolumeNames: ["macOS"],
            isInternal: false,
            isBootDisk: true,
            isRemovable: true
        )
        XCTAssertThrowsError(try DiskFormatService.validateCandidateSafety(bootDisk, volumeName: "AsrBackup")) { err in
            XCTAssertEqual(err as? DiskFormatError, .bootDiskBlocked("disk2"))
        }

        let validExternal = ExternalDiskCandidate(
            deviceIdentifier: "disk5",
            mediaName: "Samsung T7",
            busProtocol: "USB",
            sizeBytes: 2_000_000_000_000,
            partitionScheme: "FDisk_partition_scheme",
            existingVolumeNames: ["UNTITLED"],
            isInternal: false,
            isBootDisk: false,
            isRemovable: true
        )
        XCTAssertNoThrow(try DiskFormatService.validateCandidateSafety(validExternal, volumeName: "AsrBackup"))
        XCTAssertThrowsError(try DiskFormatService.validateCandidateSafety(validExternal, volumeName: "Bad/Name"))

        XCTAssertTrue(DiskFormatService.isValidWholeDiskIdentifier("disk5"))
        XCTAssertTrue(DiskFormatService.isValidWholeDiskIdentifier("/dev/disk12"))
        XCTAssertFalse(DiskFormatService.isValidWholeDiskIdentifier("disk5s1"))
        XCTAssertFalse(DiskFormatService.isValidWholeDiskIdentifier("disk5; rm -rf /"))

        let cmds = DiskFormatService.previewCommands(
            diskIdentifier: "disk5",
            volumeName: "AsrBackup",
            filesystem: .apfs,
            enableEncryption: true
        )
        XCTAssertEqual(cmds.count, 2)
        XCTAssertTrue(cmds[0].contains("/usr/sbin/diskutil eraseDisk APFS AsrBackup GPT /dev/disk5"))
        XCTAssertTrue(cmds[1].contains("encryptVolume /Volumes/AsrBackup -user disk -stdinpassphrase"))
    }

    func testSnapshotMountPathValidationAndPostRunActionDecoding() throws {
        let suggested = DiskDiscoveryService.suggestedSnapshotMountPoint(for: "com.apple.TimeMachine.2026-12-15-080000.local")
        XCTAssertTrue(DiskDiscoveryService.isValidSnapshotMountPoint(suggested))
        XCTAssertFalse(DiskDiscoveryService.isValidSnapshotMountPoint("/"))
        XCTAssertFalse(DiskDiscoveryService.isValidSnapshotMountPoint("/tmp/AsrCloner_Snapshots"))
        XCTAssertFalse(DiskDiscoveryService.isValidSnapshotMountPoint("/tmp/AsrCloner_Snapshots/../etc"))
        XCTAssertFalse(DiskDiscoveryService.isValidSnapshotMountPoint("/tmp/AsrCloner_Snapshots/a/b"))

        // Backward-compatible decoding of legacy CloneOptions without postRunAction
        let legacyJSON = #"{"verifyChecksum":true,"useSHA256":false,"useReplication":true}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CloneOptions.self, from: legacyJSON)
        XCTAssertEqual(decoded.postRunAction, .none)
        XCTAssertEqual(PostRunAction.fromCLIArg("none"), PostRunAction.none)
        XCTAssertEqual(PostRunAction.fromCLIArg("eject"), .ejectTarget)
        XCTAssertEqual(PostRunAction.fromCLIArg("sleep"), .sleepMac)
        XCTAssertEqual(PostRunAction.fromCLIArg("eject-sleep"), .ejectAndSleep)
    }
}
