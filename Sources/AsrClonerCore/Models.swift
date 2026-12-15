import Foundation

public enum AsrClonerVersion {
    public static let current = "1.0.1"
    public static let bundleIdentifier = "com.folderv.asrcloner"
}

// MARK: - Disk & APFS Models

public struct APFSSnapshotInfo: Identifiable, Codable, Hashable {
    public var id: String { uuid.isEmpty ? name : uuid }
    public let name: String
    public let uuid: String
    public let xid: Int64
    public let purgeable: Bool
    public let limitingContainerShrink: Bool
    /// Device identifier or mount path of the specific APFS volume owning this snapshot (e.g. `disk2s1` for Data snapshots).
    public let sourceVolumeDevice: String?

    public init(
        name: String,
        uuid: String,
        xid: Int64 = 0,
        purgeable: Bool = false,
        limitingContainerShrink: Bool = false,
        sourceVolumeDevice: String? = nil
    ) {
        self.name = name
        self.uuid = uuid
        self.xid = xid
        self.purgeable = purgeable
        self.limitingContainerShrink = limitingContainerShrink
        self.sourceVolumeDevice = sourceVolumeDevice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        self.xid = try c.decodeIfPresent(Int64.self, forKey: .xid) ?? 0
        self.purgeable = try c.decodeIfPresent(Bool.self, forKey: .purgeable) ?? false
        self.limitingContainerShrink = try c.decodeIfPresent(Bool.self, forKey: .limitingContainerShrink) ?? false
        self.sourceVolumeDevice = try c.decodeIfPresent(String.self, forKey: .sourceVolumeDevice)
    }

    public var isSystemOSUpdateSnapshot: Bool {
        name.hasPrefix("com.apple.os.update-")
    }

    public var isTimeMachineLocalSnapshot: Bool {
        name.hasPrefix("com.apple.TimeMachine.")
    }
}

public struct CloneVolume: Identifiable, Codable, Hashable {
    public var id: String { deviceIdentifier }

    /// Primary device identifier (for Volume Groups, this is the System volume e.g. `disk2s2`).
    public let deviceIdentifier: String
    /// Device path e.g. `/dev/disk2s2`
    public var deviceNode: String { "/dev/\(deviceIdentifier)" }
    /// Human-visible volume name (e.g. `Macintosh HD` or `macOS15`)
    public let name: String
    /// Mount point if mounted (e.g. `/` or `/Volumes/Backup`)
    public let mountPoint: String?
    /// APFS Volume UUID
    public let volumeUUID: String
    /// Parent APFS Container reference (e.g. `disk2`)
    public let containerReference: String?
    /// Physical backing disk identifier (e.g. `disk0`)
    public let physicalStoreDisk: String?
    /// Filesystem type (e.g. `apfs`, `hfs`)
    public let filesystemType: String
    /// APFS Roles (e.g. `["System"]`, `["Data"]`, `[]`)
    public let roles: [String]
    /// If part of a macOS ROSV System+Data Volume Group
    public let isVolumeGroup: Bool
    /// Associated Data volume identifier (e.g. `disk2s1`) when `isVolumeGroup == true`
    public let pairedDataDeviceIdentifier: String?
    /// Associated Data volume name (e.g. `macOS15 - Data`)
    public let pairedDataVolumeName: String?
    /// Volume group UUID if grouped
    public let volumeGroupUUID: String?
    /// Total space used in bytes (for Volume Groups, System + Data combined)
    public let usedBytes: Int64
    /// Container ceiling / total capacity in bytes
    public let capacityBytes: Int64
    /// Container / volume free space in bytes
    public let freeBytes: Int64
    /// Whether this volume or its volume group is the currently booted macOS root (`/`)
    public let isCurrentBootVolume: Bool
    /// Whether the container has Preboot & Recovery volumes (valid bootable structure)
    public let hasBootSupportVolumes: Bool
    /// Internal vs External storage
    public let isInternal: Bool
    /// FileVault / APFS encryption enabled
    public let isEncrypted: Bool
    /// Locked encrypted volume
    public let isLocked: Bool

    public init(
        deviceIdentifier: String,
        name: String,
        mountPoint: String?,
        volumeUUID: String,
        containerReference: String?,
        physicalStoreDisk: String?,
        filesystemType: String = "apfs",
        roles: [String] = [],
        isVolumeGroup: Bool = false,
        pairedDataDeviceIdentifier: String? = nil,
        pairedDataVolumeName: String? = nil,
        volumeGroupUUID: String? = nil,
        usedBytes: Int64 = 0,
        capacityBytes: Int64 = 0,
        freeBytes: Int64 = 0,
        isCurrentBootVolume: Bool = false,
        hasBootSupportVolumes: Bool = false,
        isInternal: Bool = true,
        isEncrypted: Bool = false,
        isLocked: Bool = false
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.name = name
        self.mountPoint = mountPoint
        self.volumeUUID = volumeUUID
        self.containerReference = containerReference
        self.physicalStoreDisk = physicalStoreDisk
        self.filesystemType = filesystemType
        self.roles = roles
        self.isVolumeGroup = isVolumeGroup
        self.pairedDataDeviceIdentifier = pairedDataDeviceIdentifier
        self.pairedDataVolumeName = pairedDataVolumeName
        self.volumeGroupUUID = volumeGroupUUID
        self.usedBytes = usedBytes
        self.capacityBytes = capacityBytes
        self.freeBytes = freeBytes
        self.isCurrentBootVolume = isCurrentBootVolume
        self.hasBootSupportVolumes = hasBootSupportVolumes
        self.isInternal = isInternal
        self.isEncrypted = isEncrypted
        self.isLocked = isLocked
    }

    public var isSpecialSystemRole: Bool {
        let special: Set<String> = ["Preboot", "Recovery", "VM", "Update", "xART", "iSCPreboot", "Hardware"]
        return !special.isDisjoint(with: Set(roles))
    }

    public var isAPFS: Bool {
        filesystemType.lowercased() == "apfs"
    }

    /// Best path to pass to `asr --source` or `asr --target`.
    /// For the live booted macOS ROSV volume, `/` tells `asr` to replicate the active System+Data group cleanly.
    public var preferredASRSourcePath: String {
        if isCurrentBootVolume {
            return "/"
        }
        if let mp = mountPoint, !mp.isEmpty {
            return mp
        }
        return deviceNode
    }

    /// Target passed to `asr --target`.
    /// Mount point or `/dev/diskXsY`.
    public var preferredASRTargetPath: String {
        if let mp = mountPoint, !mp.isEmpty {
            return mp
        }
        return deviceNode
    }

    public var displaySubtitle: String {
        var parts: [String] = [deviceIdentifier]
        if isVolumeGroup {
            parts.append(L10n.t("vol.group_badge"))
        } else if !roles.isEmpty {
            parts.append(roles.joined(separator: ", "))
        } else {
            parts.append(filesystemType.uppercased())
        }
        if isCurrentBootVolume {
            parts.append(L10n.t("vol.current_boot"))
        } else if !isInternal {
            parts.append(L10n.t("vol.external"))
        }
        return parts.joined(separator: " · ")
    }
}

public struct APFSContainerInfo: Identifiable, Codable, Hashable {
    public var id: String { containerReference }
    public let containerReference: String
    public let containerUUID: String
    public let physicalStore: String?
    public let capacityCeiling: Int64
    public let capacityFree: Int64
    public let hasPreboot: Bool
    public let hasRecovery: Bool
    public let volumes: [CloneVolume]

    public init(
        containerReference: String,
        containerUUID: String,
        physicalStore: String?,
        capacityCeiling: Int64,
        capacityFree: Int64,
        hasPreboot: Bool,
        hasRecovery: Bool,
        volumes: [CloneVolume]
    ) {
        self.containerReference = containerReference
        self.containerUUID = containerUUID
        self.physicalStore = physicalStore
        self.capacityCeiling = capacityCeiling
        self.capacityFree = capacityFree
        self.hasPreboot = hasPreboot
        self.hasRecovery = hasRecovery
        self.volumes = volumes
    }
}

public struct BootabilityReport: Codable, Hashable {
    public let volumeName: String
    public let deviceIdentifier: String
    public let isAPFS: Bool
    public let hasSystemRole: Bool
    public let hasPairedDataVolume: Bool
    public let hasPrebootVolume: Bool
    public let hasRecoveryVolume: Bool
    public let isBootableStructure: Bool
    public let notes: [String]

    public init(
        volumeName: String,
        deviceIdentifier: String,
        isAPFS: Bool,
        hasSystemRole: Bool,
        hasPairedDataVolume: Bool,
        hasPrebootVolume: Bool,
        hasRecoveryVolume: Bool,
        isBootableStructure: Bool,
        notes: [String]
    ) {
        self.volumeName = volumeName
        self.deviceIdentifier = deviceIdentifier
        self.isAPFS = isAPFS
        self.hasSystemRole = hasSystemRole
        self.hasPairedDataVolume = hasPairedDataVolume
        self.hasPrebootVolume = hasPrebootVolume
        self.hasRecoveryVolume = hasRecoveryVolume
        self.isBootableStructure = isBootableStructure
        self.notes = notes
    }
}

// MARK: - Clone Mode & Options

public enum CloneMode: String, Codable, CaseIterable, Identifiable {
    case bootableFull = "bootable"
    case snapshotRestore = "snapshot"
    case snapshotDelta = "delta"
    case dataSync = "sync"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bootableFull: return L10n.t("mode.bootable.title")
        case .snapshotRestore: return L10n.t("mode.snapshot.title")
        case .snapshotDelta: return L10n.t("mode.delta.title")
        case .dataSync: return L10n.t("mode.sync.title")
        }
    }

    public var shortTitle: String {
        switch self {
        case .bootableFull: return L10n.t("mode.bootable.short")
        case .snapshotRestore: return L10n.t("mode.snapshot.short")
        case .snapshotDelta: return L10n.t("mode.delta.short")
        case .dataSync: return L10n.t("mode.sync.short")
        }
    }

    public var summary: String {
        switch self {
        case .bootableFull: return L10n.t("mode.bootable.summary")
        case .snapshotRestore: return L10n.t("mode.snapshot.summary")
        case .snapshotDelta: return L10n.t("mode.delta.summary")
        case .dataSync: return L10n.t("mode.sync.summary")
        }
    }

    public var erasesTarget: Bool {
        switch self {
        case .bootableFull, .snapshotRestore, .snapshotDelta:
            return true
        case .dataSync:
            return false
        }
    }
}

public enum PostRunAction: String, Codable, CaseIterable, Identifiable, Hashable {
    case none = "none"
    case ejectTarget = "eject"
    case sleepMac = "sleep"
    case ejectAndSleep = "eject_sleep"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return L10n.t("post.none")
        case .ejectTarget: return L10n.t("post.eject")
        case .sleepMac: return L10n.t("post.sleep")
        case .ejectAndSleep: return L10n.t("post.eject_sleep")
        }
    }

    public var shortBadge: String {
        switch self {
        case .none: return ""
        case .ejectTarget: return L10n.t("post.badge.eject")
        case .sleepMac: return L10n.t("post.badge.sleep")
        case .ejectAndSleep: return L10n.t("post.badge.eject_sleep")
        }
    }

    public static func fromCLIArg(_ raw: String) -> PostRunAction? {
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "none", "off": return PostRunAction.none
        case "eject", "unmount": return .ejectTarget
        case "sleep": return .sleepMac
        case "eject-sleep", "eject_sleep", "both": return .ejectAndSleep
        default: return nil
        }
    }
}

public struct CloneOptions: Codable, Hashable {
    public var verifyChecksum: Bool
    public var useSHA256: Bool
    public var useReplication: Bool
    public var autoCreateSnapshot: Bool
    public var toSnapshot: String?
    public var fromSnapshot: String?
    public var bufferCount: Int?
    public var bufferSizeMB: Int?
    public var preventSleep: Bool
    public var eraseTargetContainer: Bool
    public var rsyncDeleteExtraneous: Bool
    public var rsyncExcludes: [String]
    public var ignoreFullDiskAccessCheck: Bool
    public var postRunAction: PostRunAction

    public init(
        verifyChecksum: Bool = true,
        useSHA256: Bool = false,
        useReplication: Bool = true,
        autoCreateSnapshot: Bool = false,
        toSnapshot: String? = nil,
        fromSnapshot: String? = nil,
        bufferCount: Int? = nil,
        bufferSizeMB: Int? = nil,
        preventSleep: Bool = true,
        eraseTargetContainer: Bool = false,
        rsyncDeleteExtraneous: Bool = true,
        rsyncExcludes: [String] = [
            ".Spotlight-V100",
            ".fseventsd",
            ".Trashes",
            ".DocumentRevisions-V100",
            ".TemporaryItems",
            "Library/Caches"
        ],
        ignoreFullDiskAccessCheck: Bool = false,
        postRunAction: PostRunAction = .none
    ) {
        self.verifyChecksum = verifyChecksum
        self.useSHA256 = useSHA256
        self.useReplication = useReplication
        self.autoCreateSnapshot = autoCreateSnapshot
        self.toSnapshot = toSnapshot
        self.fromSnapshot = fromSnapshot
        self.bufferCount = bufferCount
        self.bufferSizeMB = bufferSizeMB
        self.preventSleep = preventSleep
        self.eraseTargetContainer = eraseTargetContainer
        self.rsyncDeleteExtraneous = rsyncDeleteExtraneous
        self.rsyncExcludes = rsyncExcludes
        self.ignoreFullDiskAccessCheck = ignoreFullDiskAccessCheck
        self.postRunAction = postRunAction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.verifyChecksum = try c.decodeIfPresent(Bool.self, forKey: .verifyChecksum) ?? true
        self.useSHA256 = try c.decodeIfPresent(Bool.self, forKey: .useSHA256) ?? false
        self.useReplication = try c.decodeIfPresent(Bool.self, forKey: .useReplication) ?? true
        self.autoCreateSnapshot = try c.decodeIfPresent(Bool.self, forKey: .autoCreateSnapshot) ?? false
        self.toSnapshot = try c.decodeIfPresent(String.self, forKey: .toSnapshot)
        self.fromSnapshot = try c.decodeIfPresent(String.self, forKey: .fromSnapshot)
        self.bufferCount = try c.decodeIfPresent(Int.self, forKey: .bufferCount)
        self.bufferSizeMB = try c.decodeIfPresent(Int.self, forKey: .bufferSizeMB)
        self.preventSleep = try c.decodeIfPresent(Bool.self, forKey: .preventSleep) ?? true
        self.eraseTargetContainer = try c.decodeIfPresent(Bool.self, forKey: .eraseTargetContainer) ?? false
        self.rsyncDeleteExtraneous = try c.decodeIfPresent(Bool.self, forKey: .rsyncDeleteExtraneous) ?? true
        self.rsyncExcludes = try c.decodeIfPresent([String].self, forKey: .rsyncExcludes) ?? [
            ".Spotlight-V100",
            ".fseventsd",
            ".Trashes",
            ".DocumentRevisions-V100",
            ".TemporaryItems",
            "Library/Caches"
        ]
        self.ignoreFullDiskAccessCheck = try c.decodeIfPresent(Bool.self, forKey: .ignoreFullDiskAccessCheck) ?? false
        self.postRunAction = try c.decodeIfPresent(PostRunAction.self, forKey: .postRunAction) ?? .none
    }
}

// MARK: - Schedule & Saved Tasks

public enum ScheduleFrequency: String, Codable, CaseIterable, Identifiable {
    case manual = "manual"
    case daily = "daily"
    case weekly = "weekly"
    case hourly = "hourly"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual: return L10n.t("sched.manual")
        case .hourly: return L10n.t("sched.hourly")
        case .daily: return L10n.t("sched.daily")
        case .weekly: return L10n.t("sched.weekly")
        }
    }
}

public struct TaskSchedule: Codable, Hashable {
    public var frequency: ScheduleFrequency
    public var hour: Int
    public var minute: Int
    /// 1 = Sunday ... 7 = Saturday (launchd Weekday: 0/7 = Sunday, 1 = Monday ... 6 = Saturday)
    public var weekday: Int

    public init(frequency: ScheduleFrequency = .manual, hour: Int = 3, minute: Int = 0, weekday: Int = 1) {
        self.frequency = frequency
        self.hour = hour
        self.minute = minute
        self.weekday = weekday
    }

    public var summaryText: String {
        let timeStr = String(format: "%02d:%02d", hour, minute)
        switch frequency {
        case .manual: return L10n.t("sched.summary.manual")
        case .hourly: return L10n.t("sched.summary.hourly", String(format: "%02d", minute))
        case .daily: return L10n.t("sched.summary.daily", timeStr)
        case .weekly:
            let dayIdx = max(0, min(6, weekday % 7))
            let dayName = L10n.t("weekday.\(dayIdx)")
            return L10n.t("sched.summary.weekly", dayName, timeStr)
        }
    }
}

public enum TaskRunStatus: String, Codable {
    case idle
    case running
    case succeeded
    case failed
    case cancelled
}

public struct CloneTask: Identifiable, Codable, Hashable {
    public let id: UUID
    public var name: String
    /// Device identifier (e.g. `disk2s2`) or path (e.g. `/` or `/Volumes/Data`)
    public var sourceRef: String
    /// Display name cached for when volume is offline
    public var sourceDisplayName: String
    /// Device identifier or path for destination
    public var targetRef: String
    public var targetDisplayName: String
    public var mode: CloneMode
    public var options: CloneOptions
    public var schedule: TaskSchedule
    public var lastRunDate: Date?
    public var lastStatus: TaskRunStatus

    public init(
        id: UUID = UUID(),
        name: String = "macOS 可启动备份",
        sourceRef: String = "/",
        sourceDisplayName: String = "当前启动盘",
        targetRef: String = "",
        targetDisplayName: String = "未选择目标卷",
        mode: CloneMode = .bootableFull,
        options: CloneOptions = CloneOptions(),
        schedule: TaskSchedule = TaskSchedule(),
        lastRunDate: Date? = nil,
        lastStatus: TaskRunStatus = .idle
    ) {
        self.id = id
        self.name = name
        self.sourceRef = sourceRef
        self.sourceDisplayName = sourceDisplayName
        self.targetRef = targetRef
        self.targetDisplayName = targetDisplayName
        self.mode = mode
        self.options = options
        self.schedule = schedule
        self.lastRunDate = lastRunDate
        self.lastStatus = lastStatus
    }
}

// MARK: - Preflight, Progress & History

public enum PreflightSeverity: String, Codable, Comparable {
    case info
    case warning
    case blocker

    public static func < (lhs: PreflightSeverity, rhs: PreflightSeverity) -> Bool {
        let rank: [PreflightSeverity: Int] = [.info: 0, .warning: 1, .blocker: 2]
        return (rank[lhs] ?? 0) < (rank[rhs] ?? 0)
    }
}

public struct PreflightIssue: Identifiable, Codable, Hashable {
    public let id: UUID
    public let severity: PreflightSeverity
    public let title: String
    public let detail: String

    public init(id: UUID = UUID(), severity: PreflightSeverity, title: String, detail: String) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

public struct PreflightReport: Codable, Hashable {
    public let sourceDescription: String
    public let targetDescription: String
    public let plannedCommands: [String]
    public let issues: [PreflightIssue]

    public init(
        sourceDescription: String,
        targetDescription: String,
        plannedCommands: [String],
        issues: [PreflightIssue]
    ) {
        self.sourceDescription = sourceDescription
        self.targetDescription = targetDescription
        self.plannedCommands = plannedCommands
        self.issues = issues
    }

    public var hasBlockers: Bool {
        issues.contains { $0.severity == .blocker }
    }

    public var hasWarnings: Bool {
        issues.contains { $0.severity == .warning }
    }

    public var canProceed: Bool {
        !hasBlockers
    }
}

public enum ClonePhase: String, Codable {
    case idle
    case preflight
    case snapshotting
    case validating
    case copying
    case paused
    case verifying
    case finalizing
    case completed
    case failed
    case cancelled

    public var displayName: String {
        switch self {
        case .idle: return L10n.t("phase.idle")
        case .preflight: return L10n.t("phase.preflight")
        case .snapshotting: return L10n.t("phase.snapshotting")
        case .validating: return L10n.t("phase.validating")
        case .copying: return L10n.t("phase.copying")
        case .paused: return L10n.t("phase.paused")
        case .verifying: return L10n.t("phase.verifying")
        case .finalizing: return L10n.t("phase.finalizing")
        case .completed: return L10n.t("phase.completed")
        case .failed: return L10n.t("phase.failed")
        case .cancelled: return L10n.t("phase.cancelled")
        }
    }
}

public struct CloneProgress: Codable, Hashable {
    public var phase: ClonePhase
    /// 0.0 ... 100.0 (nil if indeterminate)
    public var percent: Double?
    public var message: String
    public var rawLine: String?
    public var timestamp: Date

    public init(
        phase: ClonePhase,
        percent: Double? = nil,
        message: String,
        rawLine: String? = nil,
        timestamp: Date = Date()
    ) {
        self.phase = phase
        self.percent = percent
        self.message = message
        self.rawLine = rawLine
        self.timestamp = timestamp
    }
}

public struct RunHistoryEntry: Identifiable, Codable, Hashable {
    public let id: UUID
    public let taskID: UUID?
    public let taskName: String
    public let mode: CloneMode
    public let source: String
    public let target: String
    public let startedAt: Date
    public let finishedAt: Date
    public let status: TaskRunStatus
    public let isDryRun: Bool
    public let commandPreview: String
    public let exitCode: Int32
    public let logOutput: String

    public init(
        id: UUID = UUID(),
        taskID: UUID? = nil,
        taskName: String,
        mode: CloneMode,
        source: String,
        target: String,
        startedAt: Date,
        finishedAt: Date,
        status: TaskRunStatus,
        isDryRun: Bool,
        commandPreview: String,
        exitCode: Int32,
        logOutput: String
    ) {
        self.id = id
        self.taskID = taskID
        self.taskName = taskName
        self.mode = mode
        self.source = source
        self.target = target
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.isDryRun = isDryRun
        self.commandPreview = commandPreview
        self.exitCode = exitCode
        self.logOutput = logOutput
    }

    public var durationSeconds: TimeInterval {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }
}

// MARK: - Formatting Helpers

public enum ByteFormatter {
    public static func string(fromBytes bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useGB, .useTB, .useMB, .useKB]
        return formatter.string(fromByteCount: bytes)
    }

    public static func durationString(from seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
