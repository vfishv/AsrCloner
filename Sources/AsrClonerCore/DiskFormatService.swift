import Foundation

// MARK: - New External Drive Setup Assistant Models & Safety Service

public enum DiskFormatFilesystem: String, Codable, CaseIterable, Identifiable, Hashable {
    case apfs = "APFS"
    case apfsCaseSensitive = "APFSX"

    public var id: String { rawValue }

    public var diskutilFormatArg: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .apfs: return L10n.t("format.fs_apfs")
        case .apfsCaseSensitive: return L10n.t("format.fs_apfsx")
        }
    }
}

public struct ExternalDiskCandidate: Identifiable, Codable, Hashable {
    public var id: String { deviceIdentifier }
    /// Whole physical disk identifier e.g. `disk5`
    public let deviceIdentifier: String
    public var deviceNode: String { "/dev/\(deviceIdentifier)" }
    public let mediaName: String
    public let busProtocol: String
    public let sizeBytes: Int64
    public let partitionScheme: String
    public let existingVolumeNames: [String]
    public let isInternal: Bool
    public let isBootDisk: Bool
    public let isRemovable: Bool

    public init(
        deviceIdentifier: String,
        mediaName: String,
        busProtocol: String,
        sizeBytes: Int64,
        partitionScheme: String,
        existingVolumeNames: [String],
        isInternal: Bool,
        isBootDisk: Bool,
        isRemovable: Bool
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.mediaName = mediaName
        self.busProtocol = busProtocol
        self.sizeBytes = sizeBytes
        self.partitionScheme = partitionScheme
        self.existingVolumeNames = existingVolumeNames
        self.isInternal = isInternal
        self.isBootDisk = isBootDisk
        self.isRemovable = isRemovable
    }

    public var displayTitle: String {
        "\(mediaName) (\(deviceIdentifier))"
    }
}

public enum DiskFormatError: Error, LocalizedError, Equatable {
    case invalidDeviceIdentifier(String)
    case invalidVolumeName(String)
    case internalDiskBlocked(String)
    case bootDiskBlocked(String)
    case diskNotFound(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidDeviceIdentifier(dev):
            return L10n.t("format.err.invalid_dev", dev)
        case let .invalidVolumeName(name):
            return L10n.t("format.err.invalid_name", name)
        case let .internalDiskBlocked(dev):
            return L10n.t("format.err.internal_blocked", dev)
        case let .bootDiskBlocked(dev):
            return L10n.t("format.err.boot_blocked", dev)
        case let .diskNotFound(dev):
            return L10n.t("format.err.not_found", dev)
        case let .commandFailed(detail):
            return detail
        }
    }
}

public final class DiskFormatService {
    private let discovery: DiskDiscoveryService

    public init(discovery: DiskDiscoveryService = DiskDiscoveryService()) {
        self.discovery = discovery
    }

    /// Strict regex ensuring only whole physical disk identifiers like `disk3`, `disk12` are accepted.
    public static func isValidWholeDiskIdentifier(_ raw: String) -> Bool {
        let normalized = normalizeDiskIdentifier(raw)
        return normalized.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil
    }

    public static func normalizeDiskIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/dev/") {
            return String(trimmed.dropFirst(5))
        }
        return trimmed
    }

    /// Pure-logic safety validation suitable for both unit testing and runtime guardrails.
    public static func validateCandidateSafety(_ candidate: ExternalDiskCandidate, volumeName: String) throws {
        guard isValidWholeDiskIdentifier(candidate.deviceIdentifier) else {
            throw DiskFormatError.invalidDeviceIdentifier(candidate.deviceIdentifier)
        }
        let cleanName = volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.count <= 64,
              !cleanName.contains("/"), !cleanName.contains(":"), !cleanName.contains("\n") else {
            throw DiskFormatError.invalidVolumeName(volumeName)
        }
        if candidate.isBootDisk {
            throw DiskFormatError.bootDiskBlocked(candidate.deviceIdentifier)
        }
        if candidate.isInternal {
            throw DiskFormatError.internalDiskBlocked(candidate.deviceIdentifier)
        }
    }

    /// Generates transparent, exact command preview shown to the user before formatting.
    public static func previewCommands(
        diskIdentifier: String,
        volumeName: String,
        filesystem: DiskFormatFilesystem,
        enableEncryption: Bool
    ) -> [String] {
        let dev = normalizeDiskIdentifier(diskIdentifier)
        let name = volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let eraseCmd = CommandSpec(
            executable: "/usr/sbin/diskutil",
            arguments: ["eraseDisk", filesystem.diskutilFormatArg, name, "GPT", "/dev/\(dev)"]
        ).shellEscapedCommand
        if enableEncryption {
            let encCmd = CommandSpec(
                executable: "/usr/sbin/diskutil",
                arguments: ["apfs", "encryptVolume", "/Volumes/\(name)", "-user", "disk", "-stdinpassphrase"]
            ).shellEscapedCommand
            return [eraseCmd, encCmd]
        }
        return [eraseCmd]
    }

    /// Read-only discovery of external, non-boot physical drives eligible for the New Drive Setup Assistant.
    public func discoverExternalPhysicalDisks() throws -> [ExternalDiskCandidate] {
        let res = try SystemCommandRunner.run("/usr/sbin/diskutil", arguments: ["list", "-plist", "external", "physical"])
        guard res.exitCode == 0 else {
            throw DiskFormatError.commandFailed("diskutil list -plist external physical failed: \(res.stderrString)")
        }
        guard let plist = try PropertyListSerialization.propertyList(from: res.stdout, options: [], format: nil) as? [String: Any] else {
            return []
        }

        let wholeDisks = plist["WholeDisks"] as? [String] ?? []
        let allDisksAndPartitions = plist["AllDisksAndPartitions"] as? [[String: Any]] ?? []

        // Determine the physical whole disk(s) backing the active boot volume `/`
        let bootWholeDisks = resolveBootWholeDisks()

        var candidates: [ExternalDiskCandidate] = []
        for dev in wholeDisks {
            guard Self.isValidWholeDiskIdentifier(dev) else { continue }
            guard let info = discovery.fetchDiskInfo(for: dev) else { continue }

            let isInternal = (info["Internal"] as? Bool) ?? true
            let isDiskImage = (info["VirtualOrPhysical"] as? String)?.lowercased() == "virtual"
            let mediaName = (info["MediaName"] as? String)
                ?? (info["IORegistryEntryName"] as? String)
                ?? dev
            let bus = (info["BusProtocol"] as? String) ?? "External"
            let size = (info["TotalSize"] as? NSNumber)?.int64Value
                ?? (info["Size"] as? NSNumber)?.int64Value
                ?? 0
            let removable = (info["RemovableMediaOrExternalDevice"] as? Bool) ?? !isInternal

            // Skip internal disks, virtual disk images, or anything backing `/`
            let isBoot = bootWholeDisks.contains(dev)
            if isInternal || isDiskImage || isBoot || size <= 0 {
                continue
            }

            // Extract existing partition scheme & volume names for user visibility before erase
            var scheme = (info["Content"] as? String) ?? "Unknown"
            var existingVols: [String] = []
            if let entry = allDisksAndPartitions.first(where: { ($0["DeviceIdentifier"] as? String) == dev }) {
                if let content = entry["Content"] as? String, !content.isEmpty {
                    scheme = content
                }
                if let parts = entry["Partitions"] as? [[String: Any]] {
                    for p in parts {
                        if let vName = p["VolumeName"] as? String, !vName.isEmpty {
                            existingVols.append(vName)
                        }
                    }
                }
            }

            candidates.append(
                ExternalDiskCandidate(
                    deviceIdentifier: dev,
                    mediaName: mediaName,
                    busProtocol: bus,
                    sizeBytes: size,
                    partitionScheme: scheme,
                    existingVolumeNames: existingVols,
                    isInternal: isInternal,
                    isBootDisk: isBoot,
                    isRemovable: removable
                )
            )
        }

        return candidates
    }

    /// Re-verifies live safety invariants and formats an external physical disk to GPT + APFS (optionally enabling FileVault encryption via stdin passphrase).
    public func formatExternalDisk(
        diskIdentifier: String,
        volumeName: String,
        filesystem: DiskFormatFilesystem = .apfs,
        encryptionPassphrase: String? = nil
    ) throws -> String {
        let dev = Self.normalizeDiskIdentifier(diskIdentifier)
        guard Self.isValidWholeDiskIdentifier(dev) else {
            throw DiskFormatError.invalidDeviceIdentifier(diskIdentifier)
        }

        let cleanName = volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let bootWholeDisks = resolveBootWholeDisks()
        guard let info = discovery.fetchDiskInfo(for: dev) else {
            throw DiskFormatError.diskNotFound(dev)
        }

        let isInternal = (info["Internal"] as? Bool) ?? true
        let isBoot = bootWholeDisks.contains(dev)
        let candidate = ExternalDiskCandidate(
            deviceIdentifier: dev,
            mediaName: (info["MediaName"] as? String) ?? dev,
            busProtocol: (info["BusProtocol"] as? String) ?? "External",
            sizeBytes: (info["TotalSize"] as? NSNumber)?.int64Value ?? 0,
            partitionScheme: (info["Content"] as? String) ?? "",
            existingVolumeNames: [],
            isInternal: isInternal,
            isBootDisk: isBoot,
            isRemovable: !isInternal
        )
        try Self.validateCandidateSafety(candidate, volumeName: cleanName)

        let eraseRes = try SystemCommandRunner.run(
            "/usr/sbin/diskutil",
            arguments: ["eraseDisk", filesystem.diskutilFormatArg, cleanName, "GPT", "/dev/\(dev)"]
        )
        guard eraseRes.exitCode == 0 else {
            throw DiskFormatError.commandFailed(
                eraseRes.stderrString.isEmpty ? eraseRes.stdoutString : eraseRes.stderrString
            )
        }

        var output = eraseRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

        // Optional FileVault / APFS encryption (passphrase piped strictly via stdin, NEVER logged or passed in argv)
        if let pass = encryptionPassphrase, !pass.isEmpty {
            let mountTarget = "/Volumes/\(cleanName)"
            let encRes = try runWithStdin(
                executable: "/usr/sbin/diskutil",
                arguments: ["apfs", "encryptVolume", mountTarget, "-user", "disk", "-stdinpassphrase"],
                stdinText: "\(pass)\n"
            )
            guard encRes.exitCode == 0 else {
                let errDetail = encRes.stderrString.isEmpty ? encRes.stdoutString : encRes.stderrString
                throw DiskFormatError.commandFailed(L10n.t("format.err.encrypt_failed", errDetail))
            }
            let encOut = encRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !encOut.isEmpty {
                output += "\n\(encOut)"
            }
        }

        return output
    }

    private func resolveBootWholeDisks() -> Set<String> {
        var result: Set<String> = []
        if let rootInfo = discovery.fetchDiskInfo(for: "/") {
            if let parentWhole = rootInfo["ParentWholeDisk"] as? String, !parentWhole.isEmpty {
                result.insert(parentWhole)
            }
            if let dev = rootInfo["DeviceIdentifier"] as? String, !dev.isEmpty {
                result.insert(dev)
                // Also inspect container physical store backing `/`
                if let containerRef = rootInfo["ParentWholeDisk"] as? String,
                   let apfsContainers = try? discovery.discoverContainers(includeSpecialVolumes: true),
                   let c = apfsContainers.first(where: { $0.containerReference == containerRef }),
                   let store = c.physicalStore {
                    result.insert(store)
                    if let storeInfo = discovery.fetchDiskInfo(for: store),
                       let physWhole = storeInfo["ParentWholeDisk"] as? String {
                        result.insert(physWhole)
                    }
                }
            }
        }
        return result
    }

    private func runWithStdin(executable: String, arguments: [String], stdinText: String) throws -> ProcessRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        if let data = stdinText.data(using: .utf8) {
            inPipe.fileHandleForWriting.write(data)
        }
        try? inPipe.fileHandleForWriting.close()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ProcessRunResult(exitCode: process.terminationStatus, stdout: outData, stderr: errData)
    }
}
