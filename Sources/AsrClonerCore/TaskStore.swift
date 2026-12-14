import Foundation

public final class TaskStore {
    public let baseDirectory: URL
    public let tasksFileURL: URL
    public let historyFileURL: URL

    public init(baseDirectory: URL? = nil) {
        let dir: URL
        if let custom = baseDirectory {
            dir = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            dir = appSupport.appendingPathComponent("AsrCloner", isDirectory: true)
        }
        self.baseDirectory = dir
        self.tasksFileURL = dir.appendingPathComponent("tasks.json")
        self.historyFileURL = dir.appendingPathComponent("history.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: - Tasks

    public func loadTasks() -> [CloneTask] {
        guard let data = try? Data(contentsOf: tasksFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CloneTask].self, from: data)) ?? []
    }

    public func saveTasks(_ tasks: [CloneTask]) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(tasks)
        try data.write(to: tasksFileURL, options: .atomic)
    }

    public func upsertTask(_ task: CloneTask) throws {
        var tasks = loadTasks()
        if let idx = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[idx] = task
        } else {
            tasks.append(task)
        }
        try saveTasks(tasks)
    }

    public func deleteTask(id: UUID) throws {
        var tasks = loadTasks()
        tasks.removeAll { $0.id == id }
        try saveTasks(tasks)
    }

    // MARK: - Run History

    public func loadHistory() -> [RunHistoryEntry] {
        guard let data = try? Data(contentsOf: historyFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([RunHistoryEntry].self, from: data)) ?? []
    }

    public func appendHistory(_ entry: RunHistoryEntry, maxEntries: Int = 100) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        var entries = loadHistory()
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entries)
        try data.write(to: historyFileURL, options: .atomic)
    }

    public func clearHistory() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try "[]".data(using: .utf8)?.write(to: historyFileURL, options: .atomic)
    }
}
