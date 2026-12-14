import Foundation

public final class SchedulerService {

    public init() {}

    public func launchLabel(for taskID: UUID) -> String {
        "com.folderv.asrcloner.task.\(taskID.uuidString.lowercased())"
    }

    public func plistURL(for taskID: UUID, systemDaemon: Bool = false) -> URL {
        let filename = "\(launchLabel(for: taskID)).plist"
        if systemDaemon {
            return URL(fileURLWithPath: "/Library/LaunchDaemons/\(filename)")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(filename)")
    }

    /// Generates a macOS launchd plist dictionary for running a saved task automatically via `asrcloner`.
    public func generateLaunchdPlist(
        task: CloneTask,
        cliPath: String,
        logDirectory: URL? = nil
    ) -> [String: Any] {
        let label = launchLabel(for: task.id)
        let logDir = logDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AsrCloner")

        var dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [
                cliPath,
                "task",
                "run",
                task.id.uuidString,
                "--yes"
            ],
            "StandardOutPath": logDir.appendingPathComponent("\(label).out.log").path,
            "StandardErrorPath": logDir.appendingPathComponent("\(label).err.log").path,
            "RunAtLoad": false
        ]

        switch task.schedule.frequency {
        case .manual:
            break
        case .hourly:
            dict["StartCalendarInterval"] = [
                "Minute": max(0, min(59, task.schedule.minute))
            ]
        case .daily:
            dict["StartCalendarInterval"] = [
                "Hour": max(0, min(23, task.schedule.hour)),
                "Minute": max(0, min(59, task.schedule.minute))
            ]
        case .weekly:
            dict["StartCalendarInterval"] = [
                "Weekday": max(0, min(6, task.schedule.weekday % 7)),
                "Hour": max(0, min(23, task.schedule.hour)),
                "Minute": max(0, min(59, task.schedule.minute))
            ]
        }

        return dict
    }

    public func generatePlistXML(task: CloneTask, cliPath: String) throws -> String {
        let dict = generateLaunchdPlist(task: task, cliPath: cliPath)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Installs a user LaunchAgent plist (or system LaunchDaemon if running as root).
    public func installSchedule(for task: CloneTask, cliPath: String) throws -> URL {
        let isRoot = CloneEngine.isRunningAsRoot
        let targetURL = plistURL(for: task.id, systemDaemon: isRoot)
        let xml = try generatePlistXML(task: task, cliPath: cliPath)

        let logDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AsrCloner")
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try xml.write(to: targetURL, atomically: true, encoding: .utf8)

        // Load with launchctl
        _ = try? SystemCommandRunner.run("/bin/launchctl", arguments: ["unload", targetURL.path])
        _ = try? SystemCommandRunner.run("/bin/launchctl", arguments: ["load", "-w", targetURL.path])
        return targetURL
    }

    public func removeSchedule(for taskID: UUID) {
        for systemDaemon in [false, true] {
            let url = plistURL(for: taskID, systemDaemon: systemDaemon)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try? SystemCommandRunner.run("/bin/launchctl", arguments: ["unload", "-w", url.path])
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public func isScheduled(taskID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: plistURL(for: taskID, systemDaemon: false).path)
            || FileManager.default.fileExists(atPath: plistURL(for: taskID, systemDaemon: true).path)
    }
}
