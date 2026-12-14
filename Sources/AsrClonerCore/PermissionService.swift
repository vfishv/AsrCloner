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

public struct PermissionStatusReport: Codable, Equatable {
    public let fullDiskAccess: FullDiskAccessStatus
    public let probedPath: String?
    public let isRunningAsRoot: Bool
    public let asrAvailable: Bool
    public let diskutilAvailable: Bool
    public let tmutilAvailable: Bool
    public let rsyncAvailable: Bool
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
        self.helperBinaryPath = helperBinaryPath
        self.powerStatus = powerStatus
        self.systemSettingsURL = systemSettingsURL
    }

    public var allCoreToolsAvailable: Bool {
        asrAvailable && diskutilAvailable && tmutilAvailable && rsyncAvailable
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

    /// Returns a comprehensive permission & system tooling report.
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
            helperBinaryPath: CloneEngine.locateHelperBinary(),
            powerStatus: PowerAssertionService.inspectPowerStatus()
        )
    }
}
