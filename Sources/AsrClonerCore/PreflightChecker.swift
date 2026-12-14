import Foundation

public final class PreflightChecker {
    private let discovery: DiskDiscoveryService
    private let permissions: PermissionService

    public init(
        discovery: DiskDiscoveryService = DiskDiscoveryService(),
        permissions: PermissionService = PermissionService()
    ) {
        self.discovery = discovery
        self.permissions = permissions
    }

    /// Evaluates safety, permissions (Full Disk Access), capacity, APFS structure, power, and snapshot prerequisites.
    public func evaluate(
        sourceRef: String,
        targetRef: String,
        mode: CloneMode,
        options: CloneOptions,
        knownVolumes: [CloneVolume]? = nil,
        sourceSnapshots: [APFSSnapshotInfo]? = nil,
        targetSnapshots: [APFSSnapshotInfo]? = nil,
        fullDiskAccessOverride: FullDiskAccessStatus? = nil,
        powerStatusOverride: PowerStatus? = nil
    ) -> PreflightReport {
        var issues: [PreflightIssue] = []

        // 0. macOS Full Disk Access (TCC) check
        let fdaStatus = fullDiskAccessOverride ?? permissions.checkFullDiskAccess().status
        switch fdaStatus {
        case .granted:
            issues.append(
                PreflightIssue(
                    severity: .info,
                    title: L10n.t("pf.fda_ok.title"),
                    detail: L10n.t("pf.fda_ok.detail")
                )
            )
        case .denied:
            let detailText = mode == .dataSync
                ? L10n.t("pf.fda_denied.detail_sync")
                : L10n.t("pf.fda_denied.detail_asr")
            issues.append(
                PreflightIssue(
                    severity: options.ignoreFullDiskAccessCheck ? .warning : .blocker,
                    title: L10n.t("pf.fda_denied.title"),
                    detail: detailText
                )
            )
        case .unknown:
            issues.append(
                PreflightIssue(
                    severity: .warning,
                    title: L10n.t("pf.fda_unknown.title"),
                    detail: L10n.t("pf.fda_unknown.detail")
                )
            )
        }

        let trimmedSource = sourceRef.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = targetRef.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedSource.isEmpty {
            issues.append(PreflightIssue(severity: .blocker, title: L10n.t("pf.no_source.title"), detail: L10n.t("pf.no_source.detail")))
        }
        if trimmedTarget.isEmpty {
            issues.append(PreflightIssue(severity: .blocker, title: L10n.t("pf.no_target.title"), detail: L10n.t("pf.no_target.detail")))
        }

        let volumes = knownVolumes ?? ((try? discovery.discoverAllVolumes(includeSpecialVolumes: true)) ?? [])
        let sourceVol = try? discovery.resolveVolume(reference: trimmedSource, from: volumes)
        let targetVol = try? discovery.resolveVolume(reference: trimmedTarget, from: volumes)

        let resolvedSourcePath = resolveSourcePath(raw: trimmedSource, volume: sourceVol, mode: mode)
        let resolvedTargetPath = resolveTargetPath(raw: trimmedTarget, volume: targetVol, mode: mode)

        // 1. Critical protection: Never overwrite the live boot volume!
        if trimmedTarget == "/" || (targetVol?.isCurrentBootVolume == true) {
            issues.append(
                PreflightIssue(
                    severity: .blocker,
                    title: L10n.t("pf.boot_target.title"),
                    detail: L10n.t("pf.boot_target.detail")
                )
            )
        }

        // 2. Source & Target collision check
        if !trimmedSource.isEmpty && !trimmedTarget.isEmpty {
            let sameRaw = resolvedSourcePath == resolvedTargetPath
            let sameDev = sourceVol != nil && targetVol != nil && sourceVol?.deviceIdentifier == targetVol?.deviceIdentifier
            let sameGroup = sourceVol?.volumeGroupUUID != nil
                && targetVol?.volumeGroupUUID != nil
                && sourceVol?.volumeGroupUUID == targetVol?.volumeGroupUUID
            if sameRaw || sameDev || sameGroup {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.same_vol.title"),
                        detail: L10n.t("pf.same_vol.detail")
                    )
                )
            }
        }

        // 3. Special APFS system roles protection
        if let tgt = targetVol, tgt.isSpecialSystemRole {
            issues.append(
                PreflightIssue(
                    severity: .blocker,
                    title: L10n.t("pf.special_role.title", tgt.roles.joined(separator: ",")),
                    detail: L10n.t("pf.special_role.detail")
                )
            )
        }

        // 4. Locked encrypted volumes
        if let src = sourceVol, src.isLocked {
            issues.append(
                PreflightIssue(
                    severity: .blocker,
                    title: L10n.t("pf.src_locked.title"),
                    detail: L10n.t("pf.src_locked.detail", src.name)
                )
            )
        }
        if let tgt = targetVol, tgt.isLocked {
            issues.append(
                PreflightIssue(
                    severity: .blocker,
                    title: L10n.t("pf.tgt_locked.title"),
                    detail: L10n.t("pf.tgt_locked.detail", tgt.name)
                )
            )
        }

        // 5. Capacity validation
        if let src = sourceVol, let tgt = targetVol, src.usedBytes > 0, tgt.capacityBytes > 0 {
            let availableForTarget = mode.erasesTarget ? (tgt.freeBytes + tgt.usedBytes) : tgt.freeBytes
            let requiredBytes = Int64(Double(src.usedBytes) * 1.02)
            if requiredBytes > availableForTarget {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.low_space.title"),
                        detail: L10n.t(
                            "pf.low_space.detail",
                            ByteFormatter.string(fromBytes: src.usedBytes),
                            ByteFormatter.string(fromBytes: requiredBytes),
                            ByteFormatter.string(fromBytes: availableForTarget)
                        )
                    )
                )
            } else {
                issues.append(
                    PreflightIssue(
                        severity: .info,
                        title: L10n.t("pf.space_ok.title"),
                        detail: L10n.t(
                            "pf.space_ok.detail",
                            ByteFormatter.string(fromBytes: src.usedBytes),
                            ByteFormatter.string(fromBytes: availableForTarget)
                        )
                    )
                )
            }
        }

        // 6. Mode-specific checks
        switch mode {
        case .bootableFull:
            if let tgt = targetVol, !tgt.isAPFS {
                issues.append(
                    PreflightIssue(
                        severity: .warning,
                        title: L10n.t("pf.not_apfs.title"),
                        detail: L10n.t("pf.not_apfs.detail")
                    )
                )
            }
            if let tgt = targetVol, tgt.isInternal {
                issues.append(
                    PreflightIssue(
                        severity: .warning,
                        title: L10n.t("pf.internal_target.title", tgt.name),
                        detail: L10n.t("pf.internal_target.detail")
                    )
                )
            }
            if let src = sourceVol, src.isVolumeGroup {
                issues.append(
                    PreflightIssue(
                        severity: .info,
                        title: L10n.t("pf.rosv_detected.title"),
                        detail: L10n.t("pf.rosv_detected.detail")
                    )
                )
            }

        case .snapshotRestore:
            let toSnap = options.toSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if toSnap.isEmpty {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.no_to_snap.title"),
                        detail: L10n.t("pf.no_to_snap.detail")
                    )
                )
            } else if let snaps = sourceSnapshots {
                let exists = snaps.contains { $0.name == toSnap || $0.uuid.caseInsensitiveCompare(toSnap) == .orderedSame }
                if !exists {
                    issues.append(
                        PreflightIssue(
                            severity: .blocker,
                            title: L10n.t("pf.src_snap_missing.title"),
                            detail: L10n.t("pf.src_snap_missing.detail", toSnap)
                        )
                    )
                }
            }

        case .snapshotDelta:
            let fromSnap = options.fromSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let toSnap = options.toSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if fromSnap.isEmpty || toSnap.isEmpty {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.delta_missing_args.title"),
                        detail: L10n.t("pf.delta_missing_args.detail")
                    )
                )
            } else if fromSnap == toSnap {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.delta_same.title"),
                        detail: L10n.t("pf.delta_same.detail")
                    )
                )
            } else {
                if let srcSnaps = sourceSnapshots {
                    let hasFrom = srcSnaps.contains { $0.name == fromSnap || $0.uuid.caseInsensitiveCompare(fromSnap) == .orderedSame }
                    let hasTo = srcSnaps.contains { $0.name == toSnap || $0.uuid.caseInsensitiveCompare(toSnap) == .orderedSame }
                    if !hasFrom || !hasTo {
                        issues.append(
                            PreflightIssue(
                                severity: .blocker,
                                title: L10n.t("pf.delta_src_missing.title"),
                                detail: L10n.t("pf.delta_src_missing.detail", fromSnap, toSnap)
                            )
                        )
                    }
                }
                if let tgtSnaps = targetSnapshots {
                    let hasFrom = tgtSnaps.contains { $0.name == fromSnap || $0.uuid.caseInsensitiveCompare(fromSnap) == .orderedSame }
                    if !hasFrom {
                        issues.append(
                            PreflightIssue(
                                severity: .blocker,
                                title: L10n.t("pf.delta_tgt_missing.title"),
                                detail: L10n.t("pf.delta_tgt_missing.detail", fromSnap)
                            )
                        )
                    }
                }
            }
            if !options.useReplication {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.delta_need_repl.title"),
                        detail: L10n.t("pf.delta_need_repl.detail")
                    )
                )
            }

        case .dataSync:
            if resolvedSourcePath == "/" {
                issues.append(
                    PreflightIssue(
                        severity: .warning,
                        title: L10n.t("pf.sync_root.title"),
                        detail: L10n.t("pf.sync_root.detail")
                    )
                )
            }
            if targetVol != nil && targetVol?.mountPoint == nil && !FileManager.default.fileExists(atPath: resolvedTargetPath) {
                issues.append(
                    PreflightIssue(
                        severity: .blocker,
                        title: L10n.t("pf.sync_unmounted.title"),
                        detail: L10n.t("pf.sync_unmounted.detail")
                    )
                )
            }
        }

        // 7. Power & Sleep protection checks
        let power = powerStatusOverride ?? PowerAssertionService.inspectPowerStatus()
        if power.hasBattery && !power.isOnACPower {
            let pct = power.batteryPercent ?? 100
            if pct < 25 {
                issues.append(
                    PreflightIssue(
                        severity: .warning,
                        title: L10n.t("pf.battery_low.title", pct),
                        detail: L10n.t("pf.battery_low.detail")
                    )
                )
            } else {
                issues.append(
                    PreflightIssue(
                        severity: .warning,
                        title: L10n.t("pf.battery_warn.title", pct),
                        detail: L10n.t("pf.battery_warn.detail")
                    )
                )
            }
        }
        if power.isLowPowerMode {
            issues.append(
                PreflightIssue(
                    severity: .warning,
                    title: L10n.t("pf.low_power_mode.title"),
                    detail: L10n.t("pf.low_power_mode.detail")
                )
            )
        }
        if !options.preventSleep {
            issues.append(
                PreflightIssue(
                    severity: .warning,
                    title: L10n.t("pf.no_sleep_guard.title"),
                    detail: L10n.t("pf.no_sleep_guard.detail")
                )
            )
        }

        // 8. Destructive notice
        if mode.erasesTarget && !issues.contains(where: { $0.severity == .blocker }) {
            issues.append(
                PreflightIssue(
                    severity: .warning,
                    title: L10n.t("pf.will_erase.title"),
                    detail: L10n.t("pf.will_erase.detail", targetVol?.name ?? resolvedTargetPath)
                )
            )
        }

        // 9. Platform note
        #if arch(arm64)
        if mode == .bootableFull {
            issues.append(
                PreflightIssue(
                    severity: .info,
                    title: L10n.t("pf.arm64_note.title"),
                    detail: L10n.t("pf.arm64_note.detail")
                )
            )
        }
        #endif

        let commands = ASRCommandBuilder.buildCommands(
            sourcePath: resolvedSourcePath,
            targetPath: resolvedTargetPath,
            mode: mode,
            options: options
        ).map { $0.shellEscapedCommand }

        let srcDesc = sourceVol.map { "\($0.name) (\($0.deviceIdentifier), \(resolvedSourcePath))" } ?? resolvedSourcePath
        let tgtDesc = targetVol.map { "\($0.name) (\($0.deviceIdentifier), \(resolvedTargetPath))" } ?? resolvedTargetPath

        return PreflightReport(
            sourceDescription: srcDesc,
            targetDescription: tgtDesc,
            plannedCommands: commands,
            issues: issues
        )
    }

    public func resolveSourcePath(raw: String, volume: CloneVolume?, mode: CloneMode) -> String {
        if let vol = volume {
            if mode == .dataSync, vol.isCurrentBootVolume {
                return "/System/Volumes/Data"
            }
            return vol.preferredASRSourcePath
        }
        return raw
    }

    public func resolveTargetPath(raw: String, volume: CloneVolume?, mode: CloneMode) -> String {
        if let vol = volume {
            return vol.preferredASRTargetPath
        }
        return raw
    }
}
