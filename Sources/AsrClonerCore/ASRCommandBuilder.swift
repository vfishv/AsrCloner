import Foundation

public struct CommandSpec: Equatable, Hashable, Codable {
    public let executable: String
    public let arguments: [String]
    public let requiresRoot: Bool

    public init(executable: String, arguments: [String], requiresRoot: Bool = true) {
        self.executable = executable
        self.arguments = arguments
        self.requiresRoot = requiresRoot
    }

    public var shellEscapedCommand: String {
        let parts = [executable] + arguments
        let escaped = parts.map { Self.shellEscape($0) }.joined(separator: " ")
        return requiresRoot ? "sudo \(escaped)" : escaped
    }

    public static func shellEscape(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safeChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=+@")
        if value.unicodeScalars.allSatisfy({ safeChars.contains($0) }) {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}

public enum ASRCommandBuilder {

    /// Build the exact command sequence for a clone task.
    public static func buildCommands(
        sourcePath: String,
        targetPath: String,
        mode: CloneMode,
        options: CloneOptions
    ) -> [CommandSpec] {
        switch mode {
        case .bootableFull, .snapshotRestore, .snapshotDelta:
            var commands: [CommandSpec] = []

            if options.autoCreateSnapshot && mode == .bootableFull && sourcePath == "/" {
                commands.append(
                    CommandSpec(
                        executable: "/usr/bin/tmutil",
                        arguments: ["localsnapshot"],
                        requiresRoot: false
                    )
                )
            }

            var args: [String] = [
                "restore",
                "--source", sourcePath,
                "--target", targetPath,
                "--erase",
                "--noprompt",
                "--puppetstrings"
            ]

            if options.useReplication {
                args.append("--useReplication")
            } else {
                args.append("--useInverter")
            }

            if !options.verifyChecksum {
                args.append("--noverify")
            } else if options.useSHA256 {
                args.append("--SHA256")
            }

            if let count = options.bufferCount, count > 0 {
                args.append(contentsOf: ["--buffers", String(count)])
            }
            if let sizeMB = options.bufferSizeMB, sizeMB > 0 {
                args.append(contentsOf: ["--buffersize", "\(sizeMB)m"])
            }

            switch mode {
            case .snapshotRestore:
                if let toSnap = options.toSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines), !toSnap.isEmpty {
                    args.append(contentsOf: ["--toSnapshot", toSnap])
                }
            case .snapshotDelta:
                if let fromSnap = options.fromSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines), !fromSnap.isEmpty {
                    args.append(contentsOf: ["--fromSnapshot", fromSnap])
                }
                if let toSnap = options.toSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines), !toSnap.isEmpty {
                    args.append(contentsOf: ["--toSnapshot", toSnap])
                }
            default:
                break
            }

            commands.append(CommandSpec(executable: "/usr/sbin/asr", arguments: args, requiresRoot: true))
            return commands

        case .dataSync:
            let normalizedSource = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
            let normalizedTarget = targetPath.hasSuffix("/") ? targetPath : targetPath + "/"

            var args: [String] = [
                "-aHAX",
                "--numeric-ids",
                "--info=progress2",
                "--human-readable"
            ]
            // macOS built-in openrsync / rsync 2.6.9 compatibility check:
            // Avoid --info=progress2 if using legacy macOS /usr/bin/rsync 2.6.9; use --progress -v instead for universal macOS 11-26 support!
            args = [
                "-aE",
                "--partial",
                "--human-readable",
                "--progress"
            ]
            if options.rsyncDeleteExtraneous {
                args.append("--delete")
            }
            for pattern in options.rsyncExcludes {
                let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    args.append(contentsOf: ["--exclude", trimmed])
                }
            }
            args.append(normalizedSource)
            args.append(normalizedTarget)

            return [CommandSpec(executable: "/usr/bin/rsync", arguments: args, requiresRoot: true)]
        }
    }
}

// MARK: - ASR Puppetstrings & Output Parser

public final class ASROutputParser {
    private var currentPhase: ClonePhase = .validating
    private var lastPercent: Double?

    /// Matches 4-column asr --puppetstrings progress lines:
    ///   PSTT    0     100    replicate
    ///   PINF    36    100    replicate
    ///   PINF36  100   replicate        (no whitespace between tag and cur on some macOS builds)
    ///   PSTP    100   100    replicate
    private static let puppetProgressRegex = try! NSRegularExpression(
        pattern: #"^(PSTT|PINF|PSTP)\s*(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)\s+(\S+)"#
    )

    /// Fallback for 3-column PSTT/PINF/PSTP lines without a stage name.
    private static let puppetShortRegex = try! NSRegularExpression(
        pattern: #"^(PSTT|PINF|PSTP)\s*(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)\s*$"#
    )

    /// Matches XSTA status lines separated by tab or whitespace.
    private static let xstaRegex = try! NSRegularExpression(
        pattern: #"^XSTA\s+(.+)$"#
    )

    private struct StageSpec {
        let phase: ClonePhase
        let rangeStart: Double
        let rangeEnd: Double
        let chineseTitle: String
    }

    public init() {}

    /// Parses a single line from `asr --puppetstrings` or `rsync --progress`.
    public func parse(line: String, mode: CloneMode) -> CloneProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if mode == .dataSync {
            return parseRsyncLine(trimmed)
        }
        return parseASRLine(trimmed)
    }

    private func stageSpec(for rawStage: String) -> StageSpec {
        let lower = rawStage.lowercased()
        if lower.contains("setup") || lower.contains("start") || lower.contains("valid") || lower.contains("erase") || lower.contains("format") {
            return StageSpec(phase: .validating, rangeStart: 0.0, rangeEnd: 5.0, chineseTitle: L10n.t("asr.stage.setup"))
        }
        if lower.contains("replicate") || lower.contains("copy") || lower.contains("restore") || lower.contains("block") {
            return StageSpec(phase: .copying, rangeStart: 5.0, rangeEnd: 95.0, chineseTitle: L10n.t("asr.stage.replicate"))
        }
        if lower.contains("verify") || lower.contains("check") || lower.contains("csum") || lower.contains("sha") {
            return StageSpec(phase: .verifying, rangeStart: 95.0, rangeEnd: 99.0, chineseTitle: L10n.t("asr.stage.verify"))
        }
        if lower.contains("invert") || lower.contains("bless") || lower.contains("finish") || lower.contains("preboot") || lower.contains("recovery") || lower.contains("cleanup") {
            return StageSpec(phase: .finalizing, rangeStart: 99.0, rangeEnd: 100.0, chineseTitle: L10n.t("asr.stage.finalize"))
        }
        return StageSpec(phase: currentPhase == .idle ? .copying : currentPhase, rangeStart: 5.0, rangeEnd: 95.0, chineseTitle: L10n.t("asr.stage.generic", rawStage))
    }

    private func weightedPercent(fraction: Double, spec: StageSpec) -> Double {
        let clampedFraction = max(0.0, min(1.0, fraction))
        let weighted = spec.rangeStart + (spec.rangeEnd - spec.rangeStart) * clampedFraction
        return max(0.0, min(100.0, weighted))
    }

    private func parseASRLine(_ line: String) -> CloneProgress {
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)

        // 1. Primary 4-column puppetstrings protocol: PSTT / PINF / PSTP <cur> <max> <stage>
        if let match = Self.puppetProgressRegex.firstMatch(in: line, range: fullRange),
           let tagRange = Range(match.range(at: 1), in: line),
           let curRange = Range(match.range(at: 2), in: line),
           let maxRange = Range(match.range(at: 3), in: line),
           let stageRange = Range(match.range(at: 4), in: line),
           let cur = Double(line[curRange]),
           let maxVal = Double(line[maxRange]) {
            let tag = String(line[tagRange])
            let stageName = String(line[stageRange])
            let spec = stageSpec(for: stageName)

            let rawFraction: Double
            if tag == "PSTP" {
                rawFraction = 1.0
            } else {
                rawFraction = maxVal > 0 ? max(0.0, min(1.0, cur / maxVal)) : 0.0
            }

            let stagePct = Int((rawFraction * 100.0).rounded())
            let overallPct = weightedPercent(fraction: rawFraction, spec: spec)

            currentPhase = spec.phase
            lastPercent = overallPct

            let message: String
            switch tag {
            case "PSTT":
                message = "\(spec.chineseTitle) (\(L10n.t("asr.stage.start_suffix")))"
            case "PSTP":
                message = "\(spec.chineseTitle) (100%)"
            default:
                message = "\(spec.chineseTitle) (\(stagePct)%)"
            }

            return CloneProgress(
                phase: spec.phase,
                percent: overallPct,
                message: message,
                rawLine: line
            )
        }

        // 2. Fallback 3-column puppetstrings without stage name: PSTT / PINF / PSTP <cur> <max>
        if let match = Self.puppetShortRegex.firstMatch(in: line, range: fullRange),
           let tagRange = Range(match.range(at: 1), in: line),
           let curRange = Range(match.range(at: 2), in: line),
           let maxRange = Range(match.range(at: 3), in: line),
           let cur = Double(line[curRange]),
           let maxVal = Double(line[maxRange]) {
            let tag = String(line[tagRange])
            let fraction = tag == "PSTP" ? 1.0 : (maxVal > 0 ? max(0.0, min(1.0, cur / maxVal)) : 0.0)
            let stagePct = Int((fraction * 100.0).rounded())
            let spec = stageSpec(for: currentPhase == .verifying ? "verify" : "replicate")
            let overallPct = weightedPercent(fraction: fraction, spec: spec)
            currentPhase = spec.phase
            lastPercent = overallPct
            return CloneProgress(
                phase: spec.phase,
                percent: overallPct,
                message: "\(spec.chineseTitle) (\(stagePct)%)",
                rawLine: line
            )
        }

        // 3. XSTA status lines
        if let match = Self.xstaRegex.firstMatch(in: line, range: fullRange),
           let payloadRange = Range(match.range(at: 1), in: line) {
            let payload = String(line[payloadRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let firstToken = payload.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? payload
            let tokenLower = firstToken.lowercased()

            switch tokenLower {
            case "start", "setup":
                currentPhase = .validating
                lastPercent = max(lastPercent ?? 0, 1.0)
                return CloneProgress(phase: .validating, percent: lastPercent, message: L10n.t("asr.stage.setup"), rawLine: line)
            case "copy", "restore", "replicate":
                currentPhase = .copying
                lastPercent = max(lastPercent ?? 0, 5.0)
                return CloneProgress(phase: .copying, percent: lastPercent, message: "\(L10n.t("asr.stage.replicate")) (0%)", rawLine: line)
            case "verify":
                currentPhase = .verifying
                lastPercent = max(lastPercent ?? 0, 95.0)
                return CloneProgress(phase: .verifying, percent: lastPercent, message: L10n.t("asr.stage.verify"), rawLine: line)
            case "invert", "bless", "finish":
                currentPhase = .finalizing
                lastPercent = max(lastPercent ?? 0, 99.0)
                return CloneProgress(phase: .finalizing, percent: lastPercent, message: L10n.t("asr.stage.finalize"), rawLine: line)
            default:
                return CloneProgress(phase: currentPhase, percent: lastPercent, message: L10n.t("asr.status_prefix", payload), rawLine: line)
            }
        }

        // 4. Fallback parsing for standard human-readable asr stdout/stderr lines
        let lower = line.lowercased()
        if lower.contains("validating target") {
            currentPhase = .validating
            lastPercent = max(lastPercent ?? 0, 1.0)
            return CloneProgress(phase: .validating, percent: lastPercent, message: "正在校验目标卷...", rawLine: line)
        }
        if lower.contains("validating source") {
            currentPhase = .validating
            lastPercent = max(lastPercent ?? 0, 2.0)
            return CloneProgress(phase: .validating, percent: lastPercent, message: "正在校验源卷与快照...", rawLine: line)
        }
        if lower.contains("erasing target") || lower.contains("reformatting") {
            currentPhase = .validating
            lastPercent = max(lastPercent ?? 0, 4.0)
            return CloneProgress(phase: .validating, percent: lastPercent, message: "正在准备并抹掉目标卷...", rawLine: line)
        }
        if lower.contains("replicating") || lower.contains("copying") || lower.contains("restoring") {
            currentPhase = .copying
            lastPercent = max(lastPercent ?? 0, 5.0)
            return CloneProgress(phase: .copying, percent: lastPercent, message: "正在复制 APFS 卷...", rawLine: line)
        }
        if lower.contains("verifying") {
            currentPhase = .verifying
            lastPercent = max(lastPercent ?? 0, 95.0)
            return CloneProgress(phase: .verifying, percent: lastPercent, message: "正在校验目标卷完整性...", rawLine: line)
        }
        if lower.contains("inverting") || lower.contains("preboot") || lower.contains("recovery") {
            currentPhase = .finalizing
            lastPercent = max(lastPercent ?? 0, 99.0)
            return CloneProgress(phase: .finalizing, percent: lastPercent, message: "正在完成卷组与引导配置...", rawLine: line)
        }

        // Match percentage like `....10....20....30` or `45%`
        if let pct = extractPercent(from: line) {
            let spec = stageSpec(for: currentPhase == .verifying ? "verify" : "replicate")
            let overallPct = weightedPercent(fraction: pct / 100.0, spec: spec)
            currentPhase = spec.phase
            lastPercent = overallPct
            return CloneProgress(
                phase: spec.phase,
                percent: overallPct,
                message: "\(spec.chineseTitle) (\(Int(pct.rounded()))%)",
                rawLine: line
            )
        }

        return CloneProgress(phase: currentPhase, percent: lastPercent, message: line, rawLine: line)
    }

    private func parseRsyncLine(_ line: String) -> CloneProgress {
        currentPhase = .copying
        if let pct = extractPercent(from: line) {
            lastPercent = pct
            return CloneProgress(phase: .copying, percent: pct, message: "rsync 同步中 (\(Int(pct.rounded()))%): \(line)", rawLine: line)
        }
        return CloneProgress(phase: .copying, percent: lastPercent, message: line, rawLine: line)
    }

    private func extractPercent(from text: String) -> Double? {
        // Match `85%` or `85.5%`
        if let regex = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.matches(in: text, range: range).last,
               let numRange = Range(match.range(at: 1), in: text),
               let value = Double(text[numRange]),
               value >= 0, value <= 100 {
                return value
            }
        }
        // Match asr dot bar `....10....20....30`
        if text.contains("...."),
           let regex = try? NSRegularExpression(pattern: #"\.\.\.\.(\d{1,3})"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.matches(in: text, range: range).last,
               let numRange = Range(match.range(at: 1), in: text),
               let value = Double(text[numRange]),
               value >= 0, value <= 100 {
                return value
            }
        }
        return nil
    }
}
