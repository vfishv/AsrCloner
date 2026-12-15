import Foundation
import Darwin

public enum DiskDiscoveryError: Error, LocalizedError {
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case invalidPlist(String)
    case volumeNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .commandFailed(cmd, code, stderr):
            return "命令执行失败 (\(code)): \(cmd)\n\(stderr)"
        case let .invalidPlist(context):
            return "解析系统磁盘信息 (plist) 失败: \(context)"
        case let .volumeNotFound(ref):
            return "未找到指定卷: \(ref)"
        }
    }
}

public struct ProcessRunResult {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

public enum SystemCommandRunner {
    public static func run(_ executable: String, arguments: [String]) throws -> ProcessRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()

        // Read both pipes asynchronously to avoid pipe buffer deadlocks on large outputs
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return ProcessRunResult(exitCode: process.terminationStatus, stdout: outData, stderr: errData)
    }
}

public final class DiskDiscoveryService {

    public init() {}

    /// Discovers APFS containers and builds user-friendly volume entries (grouping ROSV System+Data volumes).
    public func discoverContainers(includeSpecialVolumes: Bool = false) throws -> [APFSContainerInfo] {
        let apfsRes = try SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["apfs", "list", "-plist"])
        guard apfsRes.exitCode == 0 else {
            throw DiskDiscoveryError.commandFailed(command: "diskutil apfs list -plist", exitCode: apfsRes.exitCode, stderr: apfsRes.stderrString)
        }

        guard let apfsPlist = try PropertyListSerialization.propertyList(from: apfsRes.stdout, options: [], format: nil) as? [String: Any],
              let rawContainers = apfsPlist["Containers"] as? [[String: Any]] else {
            throw DiskDiscoveryError.invalidPlist("diskutil apfs list")
        }

        // Volume groups mapping
        let groupRes = try? SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["apfs", "listVolumeGroups", "-plist"])
        var volumeGroupsByContainer: [String: [RawVolumeGroup]] = [:]
        if let groupData = groupRes?.stdout,
           let groupPlist = try? PropertyListSerialization.propertyList(from: groupData, options: [], format: nil) as? [String: Any],
           let containers = groupPlist["Containers"] as? [[String: Any]] {
            for container in containers {
                let ref = container["ContainerReference"] as? String ?? ""
                let groups = (container["VolumeGroups"] as? [[String: Any]] ?? []).compactMap { dict -> RawVolumeGroup? in
                    guard let groupUUID = dict["APFSVolumeGroupUUID"] as? String,
                          let vols = dict["Volumes"] as? [[String: Any]] else { return nil }
                    var sysDev: String?
                    var dataDev: String?
                    for v in vols {
                        let role = v["Role"] as? String ?? ""
                        let dev = v["DeviceIdentifier"] as? String ?? ""
                        if role == "System" { sysDev = dev }
                        if role == "Data" { dataDev = dev }
                    }
                    return RawVolumeGroup(uuid: groupUUID, systemDevice: sysDev, dataDevice: dataDev)
                }
                volumeGroupsByContainer[ref] = groups
            }
        }

        // Identify the active boot root volume
        let rootInfo = fetchDiskInfo(for: "/")
        let activeBootGroupUUID = rootInfo?["APFSVolumeGroupID"] as? String
        let activeBootDevice = rootInfo?["DeviceIdentifier"] as? String ?? ""

        var containers: [APFSContainerInfo] = []

        for rawContainer in rawContainers {
            let containerRef = rawContainer["ContainerReference"] as? String ?? ""
            let containerUUID = rawContainer["APFSContainerUUID"] as? String ?? ""
            let ceiling = (rawContainer["CapacityCeiling"] as? NSNumber)?.int64Value ?? 0
            let free = (rawContainer["CapacityFree"] as? NSNumber)?.int64Value ?? 0
            let designatedStore = rawContainer["DesignatedPhysicalStore"] as? String
            let rawVolumes = rawContainer["Volumes"] as? [[String: Any]] ?? []

            // Check container internal/external status via container disk info
            let containerInfo = fetchDiskInfo(for: containerRef)
            let isInternal = (containerInfo?["Internal"] as? Bool) ?? true

            let rolesInContainer = Set(rawVolumes.flatMap { $0["Roles"] as? [String] ?? [] })
            let hasPreboot = rolesInContainer.contains("Preboot")
            let hasRecovery = rolesInContainer.contains("Recovery")
            let hasBootSupport = hasPreboot && hasRecovery

            // Index raw volumes by DeviceIdentifier
            var rawByDev: [String: [String: Any]] = [:]
            for rv in rawVolumes {
                if let dev = rv["DeviceIdentifier"] as? String {
                    rawByDev[dev] = rv
                }
            }

            let groups = volumeGroupsByContainer[containerRef] ?? []
            var consumedDevices: Set<String> = []
            var resolvedVolumes: [CloneVolume] = []

            // 1. Emit grouped System + Data ROSV volume groups as unified volume-group entries
            for group in groups {
                guard let sysDev = group.systemDevice, let sysRaw = rawByDev[sysDev] else { continue }
                let dataDev = group.dataDevice
                let dataRaw = dataDev.flatMap { rawByDev[$0] }

                consumedDevices.insert(sysDev)
                if let d = dataDev { consumedDevices.insert(d) }

                let sysName = (sysRaw["Name"] as? String) ?? sysDev
                let dataName = dataRaw?["Name"] as? String
                let sysUsed = (sysRaw["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
                let dataUsed = (dataRaw?["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
                let sysUUID = (sysRaw["APFSVolumeUUID"] as? String) ?? ""
                let encrypted = (dataRaw?["FileVault"] as? Bool) ?? (dataRaw?["Encryption"] as? Bool) ?? (sysRaw["Encryption"] as? Bool) ?? false
                let locked = (dataRaw?["Locked"] as? Bool) ?? (sysRaw["Locked"] as? Bool) ?? false

                let isCurrentBoot = (activeBootGroupUUID != nil && activeBootGroupUUID == group.uuid)
                    || activeBootDevice == sysDev
                    || activeBootDevice.hasPrefix("\(sysDev)s")

                let mountPoint: String?
                if isCurrentBoot {
                    mountPoint = "/"
                } else {
                    mountPoint = (fetchDiskInfo(for: sysDev)?["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                }

                resolvedVolumes.append(
                    CloneVolume(
                        deviceIdentifier: sysDev,
                        name: sysName,
                        mountPoint: mountPoint,
                        volumeUUID: sysUUID,
                        containerReference: containerRef,
                        physicalStoreDisk: designatedStore,
                        filesystemType: "apfs",
                        roles: ["System", "Data"],
                        isVolumeGroup: true,
                        pairedDataDeviceIdentifier: dataDev,
                        pairedDataVolumeName: dataName,
                        volumeGroupUUID: group.uuid,
                        usedBytes: sysUsed + dataUsed,
                        capacityBytes: ceiling,
                        freeBytes: free,
                        isCurrentBootVolume: isCurrentBoot,
                        hasBootSupportVolumes: hasBootSupport,
                        isInternal: isInternal,
                        isEncrypted: encrypted,
                        isLocked: locked
                    )
                )
            }

            // 2. Emit standalone APFS volumes (and optionally special volumes)
            for rv in rawVolumes {
                guard let dev = rv["DeviceIdentifier"] as? String else { continue }
                if consumedDevices.contains(dev) { continue }

                let roles = rv["Roles"] as? [String] ?? []
                let specialRoles: Set<String> = ["Preboot", "Recovery", "VM", "Update", "xART", "iSCPreboot", "Hardware"]
                let isSpecial = !specialRoles.isDisjoint(with: Set(roles))
                if isSpecial && !includeSpecialVolumes {
                    continue
                }

                let name = (rv["Name"] as? String) ?? dev
                let uuid = (rv["APFSVolumeUUID"] as? String) ?? ""
                let used = (rv["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
                let encrypted = (rv["FileVault"] as? Bool) ?? (rv["Encryption"] as? Bool) ?? false
                let locked = (rv["Locked"] as? Bool) ?? false
                let volInfo = fetchDiskInfo(for: dev)
                let mp = (volInfo?["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }

                // Hide mounted macOS system Cryptex / Xcode Simulator runtime disk images unless includeSpecialVolumes == true
                if !includeSpecialVolumes, let mountPath = mp {
                    let hiddenPrefixes = [
                        "/System/Library/AssetsV2/",
                        "/Library/Developer/CoreSimulator/",
                        "/System/Volumes/"
                    ]
                    if hiddenPrefixes.contains(where: { mountPath.hasPrefix($0) }) {
                        continue
                    }
                }

                let isCurrentBoot = (mp == "/") || activeBootDevice == dev

                resolvedVolumes.append(
                    CloneVolume(
                        deviceIdentifier: dev,
                        name: name,
                        mountPoint: mp,
                        volumeUUID: uuid,
                        containerReference: containerRef,
                        physicalStoreDisk: designatedStore,
                        filesystemType: "apfs",
                        roles: roles,
                        isVolumeGroup: false,
                        pairedDataDeviceIdentifier: nil,
                        pairedDataVolumeName: nil,
                        volumeGroupUUID: nil,
                        usedBytes: used,
                        capacityBytes: ceiling,
                        freeBytes: free,
                        isCurrentBootVolume: isCurrentBoot,
                        hasBootSupportVolumes: hasBootSupport,
                        isInternal: isInternal,
                        isEncrypted: encrypted,
                        isLocked: locked
                    )
                )
            }

            if !includeSpecialVolumes && resolvedVolumes.isEmpty {
                continue
            }

            containers.append(
                APFSContainerInfo(
                    containerReference: containerRef,
                    containerUUID: containerUUID,
                    physicalStore: designatedStore,
                    capacityCeiling: ceiling,
                    capacityFree: free,
                    hasPreboot: hasPreboot,
                    hasRecovery: hasRecovery,
                    volumes: resolvedVolumes
                )
            )
        }

        return containers
    }

    public func discoverAllVolumes(includeSpecialVolumes: Bool = false) throws -> [CloneVolume] {
        let containers = try discoverContainers(includeSpecialVolumes: includeSpecialVolumes)
        return containers.flatMap { $0.volumes }
    }

    /// Resolves a user-provided volume reference (`/`, `/Volumes/Name`, `disk4s2`, `/dev/disk4s2`, or volume name) to a `CloneVolume`.
    public func resolveVolume(reference: String, from volumes: [CloneVolume]? = nil) throws -> CloneVolume? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let all = try volumes ?? discoverAllVolumes(includeSpecialVolumes: true)

        let normalizedDev = trimmed.hasPrefix("/dev/") ? String(trimmed.dropFirst(5)) : trimmed

        if trimmed == "/" {
            if let boot = all.first(where: { $0.isCurrentBootVolume }) {
                return boot
            }
        }

        if let exact = all.first(where: {
            $0.deviceIdentifier == normalizedDev
                || $0.mountPoint == trimmed
                || $0.volumeUUID.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.pairedDataDeviceIdentifier == normalizedDev
        }) {
            return exact
        }

        if let byName = all.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byName
        }

        return nil
    }

    public static let snapshotMountRoot = "/tmp/AsrCloner_Snapshots"

    /// Validates that a mount point is strictly inside `/tmp/AsrCloner_Snapshots/<single-component>` with zero path traversal.
    public static func isValidSnapshotMountPoint(_ path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = snapshotMountRoot + "/"
        guard std.hasPrefix(prefix) else { return false }
        let remainder = String(std.dropFirst(prefix.count))
        return !remainder.isEmpty && !remainder.contains("/") && remainder != "." && remainder != ".."
    }

    /// Generates a safe deterministic read-only mount point inside `/tmp/AsrCloner_Snapshots/`.
    public static func suggestedSnapshotMountPoint(for snapshotName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(snapshotName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = String(cleaned.prefix(96))
        let folder = trimmed.isEmpty ? "snapshot_\(Int(Date().timeIntervalSince1970))" : trimmed
        return "\(snapshotMountRoot)/\(folder)"
    }

    /// Lists APFS snapshots on a volume (device identifier or mount point).
    public func listSnapshots(for target: String) throws -> [APFSSnapshotInfo] {
        let res = try SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["apfs", "listSnapshots", target, "-plist"])
        guard res.exitCode == 0 else {
            throw DiskDiscoveryError.commandFailed(
                command: "diskutil apfs listSnapshots \(target) -plist",
                exitCode: res.exitCode,
                stderr: res.stderrString
            )
        }
        guard let plist = try PropertyListSerialization.propertyList(from: res.stdout, options: [], format: nil) as? [String: Any] else {
            return []
        }
        let rawSnaps = plist["Snapshots"] as? [[String: Any]] ?? []
        return rawSnaps.compactMap { dict in
            guard let name = dict["SnapshotName"] as? String else { return nil }
            let uuid = dict["SnapshotUUID"] as? String ?? ""
            let xid = (dict["SnapshotXID"] as? NSNumber)?.int64Value ?? 0
            let purgeable = (dict["Purgeable"] as? Bool) ?? false
            let limiting = (dict["LimitingContainerShrink"] as? Bool) ?? false
            return APFSSnapshotInfo(
                name: name,
                uuid: uuid,
                xid: xid,
                purgeable: purgeable,
                limitingContainerShrink: limiting,
                sourceVolumeDevice: target
            )
        }
    }

    /// Lists APFS snapshots across a volume (and its paired ROSV Data volume if applicable), deduplicated by UUID/name.
    public func listSnapshotsForVolume(_ volume: CloneVolume) -> [APFSSnapshotInfo] {
        var results: [APFSSnapshotInfo] = []
        var seen: Set<String> = []

        // Prefer paired Data volume first for Time Machine local snapshots, plus primary volume (System / standalone)
        var targets: [String] = []
        if let dataDev = volume.pairedDataDeviceIdentifier, !dataDev.isEmpty {
            targets.append(volume.isCurrentBootVolume ? "/System/Volumes/Data" : "/dev/\(dataDev)")
        }
        targets.append(volume.preferredASRSourcePath)

        for target in targets {
            guard let snaps = try? listSnapshots(for: target) else { continue }
            for snap in snaps {
                let key = snap.uuid.isEmpty ? snap.name : snap.uuid
                if !seen.contains(key) {
                    seen.insert(key)
                    results.append(snap)
                }
            }
        }
        return results
    }

    /// Mounts an APFS snapshot strictly read-only (`-o rdonly`) at a validated path under `/tmp/AsrCloner_Snapshots/`.
    public func mountSnapshotReadOnly(volumeDevice: String, snapshotName: String, mountPoint: String) throws -> String {
        guard Self.isValidSnapshotMountPoint(mountPoint) else {
            throw DiskDiscoveryError.commandFailed(
                command: "mount_apfs",
                exitCode: 22,
                stderr: "Invalid snapshot mount point (must be inside \(Self.snapshotMountRoot)): \(mountPoint)"
            )
        }
        let fm = FileManager.default
        try fm.createDirectory(atPath: Self.snapshotMountRoot, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
        // Ensure mount point is readable by local user even when created by root helper
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.snapshotMountRoot)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mountPoint)

        let sourceArg: String
        if volumeDevice.hasPrefix("/") {
            sourceArg = volumeDevice
        } else {
            sourceArg = "/dev/\(volumeDevice)"
        }

        let res = try SystemCommandRunner.run(
            "/sbin/mount_apfs",
            arguments: ["-o", "rdonly", "-s", snapshotName, sourceArg, mountPoint]
        )
        guard res.exitCode == 0 else {
            try? fm.removeItem(atPath: mountPoint)
            throw DiskDiscoveryError.commandFailed(
                command: "/sbin/mount_apfs -o rdonly -s \(snapshotName) \(sourceArg) \(mountPoint)",
                exitCode: res.exitCode,
                stderr: res.stderrString.isEmpty ? res.stdoutString : res.stderrString
            )
        }
        return mountPoint
    }

    /// Unmounts a previously mounted read-only snapshot under `/tmp/AsrCloner_Snapshots/` and removes its empty directory.
    public func unmountSnapshot(mountPoint: String) throws -> String {
        guard Self.isValidSnapshotMountPoint(mountPoint) else {
            throw DiskDiscoveryError.commandFailed(
                command: "umount",
                exitCode: 22,
                stderr: "Refused to unmount path outside \(Self.snapshotMountRoot): \(mountPoint)"
            )
        }

        let res = try SystemCommandRunner.run("/sbin/umount", arguments: [mountPoint])
        if res.exitCode != 0 {
            // Fallback to diskutil unmount
            let fallback = try SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["unmount", mountPoint])
            if fallback.exitCode != 0 {
                throw DiskDiscoveryError.commandFailed(
                    command: "umount \(mountPoint)",
                    exitCode: fallback.exitCode,
                    stderr: fallback.stderrString.isEmpty ? res.stderrString : fallback.stderrString
                )
            }
        }
        try? FileManager.default.removeItem(atPath: mountPoint)
        return mountPoint
    }

    /// Returns currently active mount points inside `/tmp/AsrCloner_Snapshots/` (read-only check via `statfs`).
    public func listActiveSnapshotMountPoints() -> Set<String> {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: Self.snapshotMountRoot) else {
            return []
        }
        var rootStat = stat()
        guard stat(Self.snapshotMountRoot, &rootStat) == 0 else { return [] }

        var active: Set<String> = []
        for entry in entries {
            let full = "\(Self.snapshotMountRoot)/\(entry)"
            var st = stat()
            if stat(full, &st) == 0 && st.st_dev != rootStat.st_dev {
                active.insert(full)
            }
        }
        return active
    }

    /// Creates a local APFS snapshot on the boot volume via `tmutil localsnapshot`.
    public func createLocalSnapshot() throws -> String {
        let res = try SystemCommandRunner.run("/usr/bin/tmutil", arguments: ["localsnapshot"])
        guard res.exitCode == 0 else {
            throw DiskDiscoveryError.commandFailed(command: "tmutil localsnapshot", exitCode: res.exitCode, stderr: res.stderrString)
        }
        return res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Deletes an APFS snapshot from a volume (requires root for `diskutil apfs deleteSnapshot`).
    public func deleteSnapshot(volumeDevice: String, snapshotUUIDOrName: String) throws -> String {
        let flag = UUID(uuidString: snapshotUUIDOrName) != nil ? "-uuid" : "-name"
        let res = try SystemCommandRunner.run(
            "/usr/sbin/diskutil",
            arguments: ["apfs", "deleteSnapshot", volumeDevice, flag, snapshotUUIDOrName]
        )
        guard res.exitCode == 0 else {
            throw DiskDiscoveryError.commandFailed(
                command: "diskutil apfs deleteSnapshot \(volumeDevice) \(flag) \(snapshotUUIDOrName)",
                exitCode: res.exitCode,
                stderr: res.stderrString
            )
        }
        return res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Inspects whether a target volume has the required APFS structure to boot macOS.
    public func checkBootability(for reference: String) throws -> BootabilityReport {
        let containers = try discoverContainers(includeSpecialVolumes: true)
        let allVols = containers.flatMap { $0.volumes }
        guard let volume = try resolveVolume(reference: reference, from: allVols) else {
            throw DiskDiscoveryError.volumeNotFound(reference)
        }

        let container = containers.first { $0.containerReference == volume.containerReference }
        let hasPreboot = container?.hasPreboot ?? volume.hasBootSupportVolumes
        let hasRecovery = container?.hasRecovery ?? volume.hasBootSupportVolumes
        let hasSystem = volume.isVolumeGroup || volume.roles.contains("System")
        let hasData = volume.isVolumeGroup && volume.pairedDataDeviceIdentifier != nil

        var notes: [String] = []
        if !volume.isAPFS {
            notes.append(L10n.t("boot.not_apfs"))
        }
        if !hasSystem {
            notes.append(L10n.t("boot.no_system"))
        }
        if !hasData {
            notes.append(L10n.t("boot.no_data"))
        }
        if !hasPreboot {
            notes.append(L10n.t("boot.no_preboot"))
        }
        if !hasRecovery {
            notes.append(L10n.t("boot.no_recovery"))
        }

        let isBootable = volume.isAPFS && hasSystem && hasData && hasPreboot && hasRecovery
        if isBootable {
            notes.append(L10n.t("boot.complete"))
            #if arch(arm64)
            notes.append(L10n.t("boot.arm64_hint"))
            #else
            notes.append(L10n.t("boot.intel_hint"))
            #endif
        }

        return BootabilityReport(
            volumeName: volume.name,
            deviceIdentifier: volume.deviceIdentifier,
            isAPFS: volume.isAPFS,
            hasSystemRole: hasSystem,
            hasPairedDataVolume: hasData,
            hasPrebootVolume: hasPreboot,
            hasRecoveryVolume: hasRecovery,
            isBootableStructure: isBootable,
            notes: notes
        )
    }

    public func fetchDiskInfo(for target: String) -> [String: Any]? {
        guard let res = try? SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["info", "-plist", target]),
              res.exitCode == 0,
              let plist = try? PropertyListSerialization.propertyList(from: res.stdout, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    private struct RawVolumeGroup {
        let uuid: String
        let systemDevice: String?
        let dataDevice: String?
    }
}
