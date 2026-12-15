import Foundation
import Darwin

public enum FullDiskAccessStatus: String, Codable, Equatable {
    case granted
    case denied
    case unknown

    public var displayName: String {
        switch self {
        case .granted: return L10n.t("fda.granted")
        case .denied: return L10n.t("fda.denied")
        case .unknown: return L10n.t("fda.unknown")
        }
    }
}

public struct SystemToolCheck: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let path: String
    public let available: Bool
    public let required: Bool
    public let purposeKey: String

    public init(id: String, name: String, path: String, available: Bool, required: Bool, purposeKey: String) {
        self.id = id
        self.name = name
        self.path = path
        self.available = available
        self.required = required
        self.purposeKey = purposeKey
    }

    public var localizedPurpose: String {
        L10n.t(purposeKey)
    }
}

public struct PermissionStatusReport: Codable, Equatable {
    public let fullDiskAccess: FullDiskAccessStatus
    public let probedPath: String?
    public let isRunningAsRoot: Bool
    public let asrAvailable: Bool
    public let diskutilAvailable: Bool
    public let tmutilAvailable: Bool
    public let rsyncAvailable: Bool
    public let mountAPFSAvailable: Bool
    public let umountAvailable: Bool
    public let caffeinateAvailable: Bool
    public let pmsetAvailable: Bool
    public let launchctlAvailable: Bool
    public let osascriptAvailable: Bool
    public let toolChecks: [SystemToolCheck]
    public let helperBinaryPath: String?
    public let powerStatus: PowerStatus
    public let systemSettingsURL: String

    public init(
        fullDiskAccess: FullDiskAccessStatus,
        probedPath: String?,
        isRunningAsRoot: Bool,
        asrAvailable: Bool,
        diskutilAvailable: Bool,
        tmutilAvailable: Bool,
        rsyncAvailable: Bool,
        mountAPFSAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/sbin/mount_apfs"),
        umountAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/sbin/umount"),
        caffeinateAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/usr/bin/caffeinate"),
        pmsetAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/usr/bin/pmset"),
        launchctlAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/bin/launchctl"),
        osascriptAvailable: Bool = FileManager.default.isExecutableFile(atPath: "/usr/bin/osascript"),
        toolChecks: [SystemToolCheck]? = nil,
        helperBinaryPath: String?,
        powerStatus: PowerStatus = PowerAssertionService.inspectPowerStatus(),
        systemSettingsURL: String = PermissionService.fullDiskAccessSettingsURLString
    ) {
        self.fullDiskAccess = fullDiskAccess
        self.probedPath = probedPath
        self.isRunningAsRoot = isRunningAsRoot
        self.asrAvailable = asrAvailable
        self.diskutilAvailable = diskutilAvailable
        self.tmutilAvailable = tmutilAvailable
        self.rsyncAvailable = rsyncAvailable
        self.mountAPFSAvailable = mountAPFSAvailable
        self.umountAvailable = umountAvailable
        self.caffeinateAvailable = caffeinateAvailable
        self.pmsetAvailable = pmsetAvailable
        self.launchctlAvailable = launchctlAvailable
        self.osascriptAvailable = osascriptAvailable
        self.toolChecks = toolChecks ?? [
            SystemToolCheck(id: "asr", name: "asr", path: "/usr/sbin/asr", available: asrAvailable, required: true, purposeKey: "tool.asr"),
            SystemToolCheck(id: "diskutil", name: "diskutil", path: "/usr/sbin/diskutil", available: diskutilAvailable, required: true, purposeKey: "tool.diskutil"),
            SystemToolCheck(id: "rsync", name: "rsync", path: "/usr/bin/rsync", available: rsyncAvailable, required: true, purposeKey: "tool.rsync"),
            SystemToolCheck(id: "tmutil", name: "tmutil", path: "/usr/bin/tmutil", available: tmutilAvailable, required: true, purposeKey: "tool.tmutil"),
            SystemToolCheck(id: "mount_apfs", name: "mount_apfs", path: "/sbin/mount_apfs", available: mountAPFSAvailable, required: false, purposeKey: "tool.mount_apfs"),
            SystemToolCheck(id: "umount", name: "umount", path: "/sbin/umount", available: umountAvailable, required: false, purposeKey: "tool.umount"),
            SystemToolCheck(id: "caffeinate", name: "caffeinate", path: "/usr/bin/caffeinate", available: caffeinateAvailable, required: false, purposeKey: "tool.caffeinate"),
            SystemToolCheck(id: "pmset", name: "pmset", path: "/usr/bin/pmset", available: pmsetAvailable, required: false, purposeKey: "tool.pmset"),
            SystemToolCheck(id: "launchctl", name: "launchctl", path: "/bin/launchctl", available: launchctlAvailable, required: false, purposeKey: "tool.launchctl"),
            SystemToolCheck(id: "osascript", name: "osascript", path: "/usr/bin/osascript", available: osascriptAvailable, required: false, purposeKey: "tool.osascript")
        ]
        self.helperBinaryPath = helperBinaryPath
        self.powerStatus = powerStatus
        self.systemSettingsURL = systemSettingsURL
    }

    public var allCoreToolsAvailable: Bool {
        asrAvailable && diskutilAvailable && tmutilAvailable && rsyncAvailable
    }

    public var allToolsAvailable: Bool {
        toolChecks.allSatisfy { $0.available }
    }

    public var availableToolCount: Int {
        toolChecks.filter { $0.available }.count
    }

    public var missingTools: [SystemToolCheck] {
        toolChecks.filter { !$0.available }
    }
}

public final class PermissionService {
    /// Universal URL scheme supported on macOS 11 (Big Sur) through macOS 15+ (Sequoia / 26+).
    public static let fullDiskAccessSettingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    public init() {}

    /// Silently probes macOS Full Disk Access (TCC kTCCServiceSystemPolicyAllFiles) without triggering any folder consent popups.
    /// Uses low-level `open(2)` with `O_RDONLY` because `FileManager.isReadableFile` / `access(2)` does not reliably invoke TCC checks.
    public func checkFullDiskAccess() -> (status: FullDiskAccessStatus, probedPath: String?) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidatePaths: [String] = [
            "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Safari/CloudTabs.db",
            "\(home)/Library/Messages/chat.db"
        ]

        var sawDeniedPath: String?
        let fm = FileManager.default

        for path in candidatePaths {
            // Only probe files that exist on disk
            guard fm.fileExists(atPath: path) else { continue }

            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return (.granted, path)
            } else {
                let err = errno
                if err == EPERM || err == EACCES {
                    if sawDeniedPath == nil {
                        sawDeniedPath = path
                    }
                }
            }
        }

        // Secondary directory probe: ~/Library/Mail or ~/Library/Calendars (also strictly FDA-gated, zero prompt)
        let candidateDirs: [String] = [
            "\(home)/Library/Mail",
            "\(home)/Library/Messages"
        ]
        for dir in candidateDirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
            if let dp = opendir(dir) {
                closedir(dp)
                return (.granted, dir)
            } else {
                let err = errno
                if err == EPERM || err == EACCES {
                    if sawDeniedPath == nil {
                        sawDeniedPath = dir
                    }
                }
            }
        }

        if let denied = sawDeniedPath {
            return (.denied, denied)
        }
        return (.unknown, nil)
    }

    /// Returns a comprehensive permission & system tooling report across all 10 macOS system binaries used by AsrCloner.
    public func inspectPermissions() -> PermissionStatusReport {
        let fm = FileManager.default
        let fda = checkFullDiskAccess()
        return PermissionStatusReport(
            fullDiskAccess: fda.status,
            probedPath: fda.probedPath,
            isRunningAsRoot: CloneEngine.isRunningAsRoot,
            asrAvailable: fm.isExecutableFile(atPath: "/usr/sbin/asr"),
            diskutilAvailable: fm.isExecutableFile(atPath: "/usr/sbin/diskutil"),
            tmutilAvailable: fm.isExecutableFile(atPath: "/usr/bin/tmutil"),
            rsyncAvailable: fm.isExecutableFile(atPath: "/usr/bin/rsync"),
            mountAPFSAvailable: fm.isExecutableFile(atPath: "/sbin/mount_apfs"),
            umountAvailable: fm.isExecutableFile(atPath: "/sbin/umount"),
            caffeinateAvailable: fm.isExecutableFile(atPath: "/usr/bin/caffeinate"),
            pmsetAvailable: fm.isExecutableFile(atPath: "/usr/bin/pmset"),
            launchctlAvailable: fm.isExecutableFile(atPath: "/bin/launchctl"),
            osascriptAvailable: fm.isExecutableFile(atPath: "/usr/bin/osascript"),
            helperBinaryPath: CloneEngine.locateHelperBinary(),
            powerStatus: PowerAssertionService.inspectPowerStatus()
        )
    }
}
