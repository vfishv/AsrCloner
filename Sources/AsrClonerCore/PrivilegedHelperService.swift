import Foundation
import Darwin

// MARK: - Privileged Helper Constants & Protocol

public enum PrivilegedHelperConstants {
    public static let daemonLabel = "com.folderv.asrcloner.helper"
    public static let helperInstallPath = "/Library/PrivilegedHelperTools/com.folderv.asrcloner.helper"
    public static let plistPath = "/Library/LaunchDaemons/com.folderv.asrcloner.helper.plist"
    public static let supportDirectory = "/Library/Application Support/AsrCloner"
    public static let socketPath = "/Library/Application Support/AsrCloner/helper.sock"
    public static let configPath = "/Library/Application Support/AsrCloner/helper-config.json"
    public static let activeJobPath = "/Library/Application Support/AsrCloner/active-job.json"
    public static let logDirectory = "/Library/Logs/AsrCloner"
}

public enum HelperJobState: String, Codable, Equatable {
    case running
    case paused
    case finished
    case interrupted
}

public struct ActiveJobRecord: Codable, Equatable {
    public let requestID: String
    public let job: CloneJobSpec
    public let startedAt: Date
    public var state: HelperJobState
    public var lastProgress: CloneProgress
    public var recentLogs: [String]
    public var finishedEntry: RunHistoryEntry?

    public init(
        requestID: String,
        job: CloneJobSpec,
        startedAt: Date = Date(),
        state: HelperJobState = .running,
        lastProgress: CloneProgress = CloneProgress(phase: .preflight, percent: 0, message: "任务已启动"),
        recentLogs: [String] = [],
        finishedEntry: RunHistoryEntry? = nil
    ) {
        self.requestID = requestID
        self.job = job
        self.startedAt = startedAt
        self.state = state
        self.lastProgress = lastProgress
        self.recentLogs = recentLogs
        self.finishedEntry = finishedEntry
    }
}

public struct PrivilegedHelperConfig: Codable, Equatable {
    public let authorizedUID: UInt32
    public let installedVersion: String

    public init(authorizedUID: UInt32, installedVersion: String = AsrClonerVersion.current) {
        self.authorizedUID = authorizedUID
        self.installedVersion = installedVersion
    }
}

public struct HelperPingResponse: Codable, Equatable {
    public let version: String
    public let pid: Int32
    public let euid: UInt32
    public let daemonFullDiskAccess: FullDiskAccessStatus
    public let activeRequestID: String?
    public let activeJobState: HelperJobState?
    public let activeJobName: String?
    public let activeJobPercent: Double?

    public init(
        version: String,
        pid: Int32,
        euid: UInt32,
        daemonFullDiskAccess: FullDiskAccessStatus,
        activeRequestID: String? = nil,
        activeJobState: HelperJobState? = nil,
        activeJobName: String? = nil,
        activeJobPercent: Double? = nil
    ) {
        self.version = version
        self.pid = pid
        self.euid = euid
        self.daemonFullDiskAccess = daemonFullDiskAccess
        self.activeRequestID = activeRequestID
        self.activeJobState = activeJobState
        self.activeJobName = activeJobName
        self.activeJobPercent = activeJobPercent
    }
}

public enum HelperRequest: Codable {
    case ping
    case runClone(requestID: String, job: CloneJobSpec)
    case attachActiveClone
    case getActiveJobRecord
    case clearFinishedJob(requestID: String)
    case pauseClone(requestID: String)
    case resumeClone(requestID: String)
    case cancelClone(requestID: String)
    case deleteSnapshot(volumeDevice: String, snapshotUUIDOrName: String)
    case mountSnapshot(volumeDevice: String, snapshotName: String, mountPoint: String)
    case unmountSnapshot(mountPoint: String)
    case formatExternalDisk(diskIdentifier: String, volumeName: String, filesystem: DiskFormatFilesystem, encryptionPassphrase: String?)
    case installSchedule(task: CloneTask)
    case removeSchedule(taskID: UUID)
}

public enum HelperEvent: Codable {
    case pong(HelperPingResponse)
    case jobRecord(ActiveJobRecord?)
    case progress(CloneProgress)
    case cloneFinished(RunHistoryEntry)
    case ok(message: String)
    case error(message: String)
}

public enum PrivilegedHelperError: Error, LocalizedError {
    case notInstalled
    case connectionFailed(String)
    case unauthorizedPeer
    case protocolError(String)
    case remoteError(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "Root 特权辅助服务 (com.folderv.asrcloner.helper) 尚未安装或未运行。"
        case let .connectionFailed(detail):
            return "无法连接到 Root 特权辅助服务：\(detail)"
        case .unauthorizedPeer:
            return "客户端身份校验未通过（仅允许授权管理员或 root 连接）。"
        case let .protocolError(detail):
            return "辅助服务通信协议错误：\(detail)"
        case let .remoteError(msg):
            return msg
        case let .installFailed(detail):
            return "安装或卸载 Root 辅助服务失败：\(detail)"
        }
    }
}

// MARK: - Low-level Line Framing Helpers over POSIX FD

private enum SocketIO {
    static func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(0x0A)
        try writeAll(data, to: fd)
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let sent = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if sent < 0 {
                    if errno == EINTR { continue }
                    throw PrivilegedHelperError.connectionFailed("写入 socket 失败 (errno=\(errno))")
                }
                if sent == 0 {
                    throw PrivilegedHelperError.connectionFailed("对端已关闭连接")
                }
                totalSent += sent
            }
        }
    }

    static func readLines(from fd: Int32, onLine: (Data) -> Bool) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                break
            }
            buffer.append(chunk, count: n)
            while let nlIdx = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nlIdx)
                buffer.removeSubrange(buffer.startIndex...nlIdx)
                if !line.isEmpty {
                    let shouldContinue = onLine(line)
                    if !shouldContinue { return }
                }
            }
        }

        if !buffer.isEmpty {
            _ = onLine(buffer)
        }
    }

    static func makeSockAddr(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= maxLen else {
            throw PrivilegedHelperError.connectionFailed("Socket 路径过长: \(path)")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for i in 0..<bytes.count {
                    dest[i] = bytes[i]
                }
            }
        }
        return addr
    }
}

// MARK: - Privileged Helper Client (Used by GUI & CLI)

public final class PrivilegedHelperClient {
    public let socketPath: String

    public init(socketPath: String = PrivilegedHelperConstants.socketPath) {
        self.socketPath = socketPath
    }

    public var isSocketPresent: Bool {
        FileManager.default.fileExists(atPath: socketPath)
    }

    public func ping() -> HelperPingResponse? {
        guard isSocketPresent else { return nil }
        var result: HelperPingResponse?
        do {
            try send(.ping) { event in
                if case let .pong(info) = event {
                    result = info
                }
                return false
            }
        } catch {
            return nil
        }
        return result
    }

    public func runClone(
        requestID: String = UUID().uuidString,
        job: CloneJobSpec,
        onProgress: ((CloneProgress) -> Void)? = nil
    ) throws -> RunHistoryEntry {
        var finishedEntry: RunHistoryEntry?
        var remoteErr: String?

        try send(.runClone(requestID: requestID, job: job)) { event in
            switch event {
            case let .progress(p):
                onProgress?(p)
                return true
            case let .cloneFinished(entry):
                finishedEntry = entry
                return false
            case let .error(msg):
                remoteErr = msg
                return false
            default:
                return true
            }
        }

        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        guard let entry = finishedEntry else {
            throw PrivilegedHelperError.protocolError("辅助服务在返回克隆结果前意外断开了连接。")
        }
        return entry
    }

    public func pauseClone(requestID: String) throws {
        var remoteErr: String?
        try send(.pauseClone(requestID: requestID)) { event in
            if case let .error(msg) = event { remoteErr = msg }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
    }

    public func resumeClone(requestID: String) throws {
        var remoteErr: String?
        try send(.resumeClone(requestID: requestID)) { event in
            if case let .error(msg) = event { remoteErr = msg }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
    }

    public func cancelClone(requestID: String) throws {
        var remoteErr: String?
        try send(.cancelClone(requestID: requestID)) { event in
            if case let .error(msg) = event { remoteErr = msg }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
    }

    /// Queries the current running / recently finished / interrupted job record from the daemon.
    public func getActiveJobRecord() -> ActiveJobRecord? {
        guard isSocketPresent else { return nil }
        var record: ActiveJobRecord?
        do {
            try send(.getActiveJobRecord) { event in
                if case let .jobRecord(rec) = event {
                    record = rec
                }
                return false
            }
        } catch {
            return nil
        }
        return record
    }

    /// Reattaches to an active background clone running inside the root LaunchDaemon (e.g. after WindowServer crash/relogin).
    public func attachActiveClone(
        onInitialRecord: ((ActiveJobRecord) -> Void)? = nil,
        onProgress: ((CloneProgress) -> Void)? = nil
    ) throws -> RunHistoryEntry {
        var finishedEntry: RunHistoryEntry?
        var remoteErr: String?

        try send(.attachActiveClone) { event in
            switch event {
            case let .jobRecord(rec):
                if let rec = rec {
                    onInitialRecord?(rec)
                }
                return true
            case let .progress(p):
                onProgress?(p)
                return true
            case let .cloneFinished(entry):
                finishedEntry = entry
                return false
            case let .error(msg):
                remoteErr = msg
                return false
            default:
                return true
            }
        }

        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        guard let entry = finishedEntry else {
            throw PrivilegedHelperError.protocolError("辅助服务在返回结果前断开了连接。")
        }
        return entry
    }

    public func clearFinishedJob(requestID: String) {
        _ = try? send(.clearFinishedJob(requestID: requestID)) { _ in false }
    }

    public func deleteSnapshot(volumeDevice: String, snapshotUUIDOrName: String) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.deleteSnapshot(volumeDevice: volumeDevice, snapshotUUIDOrName: snapshotUUIDOrName)) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    public func mountSnapshot(volumeDevice: String, snapshotName: String, mountPoint: String) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.mountSnapshot(volumeDevice: volumeDevice, snapshotName: snapshotName, mountPoint: mountPoint)) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    public func unmountSnapshot(mountPoint: String) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.unmountSnapshot(mountPoint: mountPoint)) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    public func formatExternalDisk(
        diskIdentifier: String,
        volumeName: String,
        filesystem: DiskFormatFilesystem,
        encryptionPassphrase: String?
    ) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.formatExternalDisk(
            diskIdentifier: diskIdentifier,
            volumeName: volumeName,
            filesystem: filesystem,
            encryptionPassphrase: encryptionPassphrase
        )) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    public func installSystemSchedule(task: CloneTask) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.installSchedule(task: task)) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    public func removeSystemSchedule(taskID: UUID) throws -> String {
        var msgOut = ""
        var remoteErr: String?
        try send(.removeSchedule(taskID: taskID)) { event in
            switch event {
            case let .ok(m): msgOut = m
            case let .error(e): remoteErr = e
            default: break
            }
            return false
        }
        if let err = remoteErr {
            throw PrivilegedHelperError.remoteError(err)
        }
        return msgOut
    }

    private func send(_ request: HelperRequest, onEvent: (HelperEvent) -> Bool) throws {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw PrivilegedHelperError.notInstalled
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PrivilegedHelperError.connectionFailed("创建 socket 失败 (errno=\(errno))")
        }
        defer { Darwin.close(fd) }

        // Prevent SIGPIPE from terminating client if daemon disconnects
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try SocketIO.makeSockAddr(path: socketPath)
        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            let err = errno
            let msg = String(cString: strerror(err))
            throw PrivilegedHelperError.connectionFailed("\(msg) (errno=\(err))")
        }

        try SocketIO.writeJSONLine(request, to: fd)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        SocketIO.readLines(from: fd) { lineData in
            guard let event = try? decoder.decode(HelperEvent.self, from: lineData) else {
                return false
            }
            return onEvent(event)
        }
    }
}

// MARK: - Privileged Helper Server (Runs as root LaunchDaemon)

public final class PrivilegedHelperServer {
    public let socketPath: String
    public let activeJobPath: String
    public let allowedUID: UInt32?

    private let discovery = DiskDiscoveryService()
    private let permissions = PermissionService()
    private let scheduler = SchedulerService()
    private let stateLock = NSLock()
    private var serverFD: Int32 = -1
    private var isStopping = false
    private var activeEngine: CloneEngine?
    private var currentJobRecord: ActiveJobRecord?
    private var subscribers: [Int32: DispatchSemaphore] = [:]
    private var lastPersistTime: Date = .distantPast

    public init(
        socketPath: String = PrivilegedHelperConstants.socketPath,
        activeJobPath: String = PrivilegedHelperConstants.activeJobPath,
        allowedUID: UInt32? = nil
    ) {
        self.socketPath = socketPath
        self.activeJobPath = activeJobPath
        self.allowedUID = allowedUID
        loadAndReconcilePersistedJob()
    }

    private func loadAndReconcilePersistedJob() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: activeJobPath)) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var record = try? decoder.decode(ActiveJobRecord.self, from: data) else { return }

        // If the daemon itself just restarted (e.g. whole-Mac reboot / kernel panic) while a job was marked `.running`,
        // mark it `.interrupted` so the GUI/CLI can guide the user to resume (rsync) or restart (asr).
        if record.state == .running || record.state == .paused {
            record.state = .interrupted
            record.lastProgress = CloneProgress(
                phase: .failed,
                percent: record.lastProgress.percent,
                message: "系统重启或内核异常导致后台克隆任务中断"
            )
            currentJobRecord = record
            persistJobRecordLocked(record)
        } else {
            currentJobRecord = record
        }
    }

    private func persistJobRecordLocked(_ record: ActiveJobRecord?) {
        let url = URL(fileURLWithPath: activeJobPath)
        guard let record = record else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(record) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func broadcastEventToSubscribers(_ event: HelperEvent, closeAfter: Bool = false) {
        stateLock.lock()
        let currentSubs = subscribers
        if closeAfter {
            subscribers.removeAll()
        }
        stateLock.unlock()

        var deadFDs: [Int32] = []
        for (fd, sem) in currentSubs {
            do {
                try SocketIO.writeJSONLine(event, to: fd)
            } catch {
                // Client disconnected (e.g., WindowServer crash / logout / GUI closed) — NEVER kill the running clone!
                deadFDs.append(fd)
                sem.signal()
            }
            if closeAfter {
                sem.signal()
            }
        }

        if !closeAfter && !deadFDs.isEmpty {
            stateLock.lock()
            for fd in deadFDs {
                subscribers.removeValue(forKey: fd)
            }
            stateLock.unlock()
        }
    }

    public func stop() {
        stateLock.lock()
        isStopping = true
        let fd = serverFD
        serverFD = -1
        let eng = activeEngine
        let subs = subscribers
        subscribers.removeAll()
        stateLock.unlock()

        eng?.cancel()
        for (_, sem) in subs {
            sem.signal()
        }
        if fd >= 0 {
            Darwin.close(fd)
        }
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    public func runForever() throws {
        // Ignore SIGPIPE globally in daemon process
        signal(SIGPIPE, SIG_IGN)

        let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent().path
        try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PrivilegedHelperError.connectionFailed("创建监听 socket 失败 (errno=\(errno))")
        }

        var addr = try SocketIO.makeSockAddr(path: socketPath)
        let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw PrivilegedHelperError.connectionFailed("绑定 socket 失败: \(String(cString: strerror(err)))")
        }

        // Allow owner (root) and admin group (gid 80) or authorized user to connect; peer UID is still verified per connection
        if geteuid() == 0 {
            // chown root:admin (0:80) and chmod 0660 so only root and admin group members can even open the socket
            _ = Darwin.chown(socketPath, 0, 80)
            _ = Darwin.chmod(socketPath, 0o660)
        } else {
            _ = Darwin.chmod(socketPath, 0o600)
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw PrivilegedHelperError.connectionFailed("监听 socket 失败: \(String(cString: strerror(err)))")
        }

        stateLock.lock()
        serverFD = fd
        isStopping = false
        stateLock.unlock()

        while true {
            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                stateLock.lock()
                let stopping = isStopping
                stateLock.unlock()
                if stopping { break }
                if errno == EINTR { continue }
                break
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard isPeerAuthorized(fd: fd) else {
            try? SocketIO.writeJSONLine(HelperEvent.error(message: PrivilegedHelperError.unauthorizedPeer.localizedDescription), to: fd)
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        SocketIO.readLines(from: fd) { lineData in
            guard let request = try? decoder.decode(HelperRequest.self, from: lineData) else {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "无法解析客户端请求 JSON"), to: fd)
                return false
            }
            self.processRequest(request, clientFD: fd)
            return false
        }
    }

    private func isPeerAuthorized(fd: Int32) -> Bool {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0 else {
            return false
        }
        // Always allow root or same UID (for unit tests)
        if peerUID == 0 || peerUID == geteuid() {
            return true
        }
        if let expected = allowedUID ?? loadAuthorizedUIDFromConfig() {
            return peerUID == expected
        }
        // Fallback: allow admin group (gid 80)
        return peerGID == 80
    }

    private func loadAuthorizedUIDFromConfig() -> UInt32? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: PrivilegedHelperConstants.configPath)),
              let cfg = try? JSONDecoder().decode(PrivilegedHelperConfig.self, from: data) else {
            return nil
        }
        return cfg.authorizedUID
    }

    private func processRequest(_ request: HelperRequest, clientFD: Int32) {
        switch request {
        case .ping:
            stateLock.lock()
            let rec = currentJobRecord
            stateLock.unlock()

            let fda = permissions.checkFullDiskAccess().status
            let resp = HelperPingResponse(
                version: AsrClonerVersion.current,
                pid: ProcessInfo.processInfo.processIdentifier,
                euid: geteuid(),
                daemonFullDiskAccess: fda,
                activeRequestID: rec?.requestID,
                activeJobState: rec?.state,
                activeJobName: rec?.job.taskName,
                activeJobPercent: rec?.lastProgress.percent
            )
            try? SocketIO.writeJSONLine(HelperEvent.pong(resp), to: clientFD)

        case .getActiveJobRecord:
            stateLock.lock()
            let rec = currentJobRecord
            stateLock.unlock()
            try? SocketIO.writeJSONLine(HelperEvent.jobRecord(rec), to: clientFD)

        case let .clearFinishedJob(requestID):
            stateLock.lock()
            if let rec = currentJobRecord, rec.state != .running, rec.state != .paused, (requestID.isEmpty || rec.requestID == requestID) {
                currentJobRecord = nil
                persistJobRecordLocked(nil)
            }
            stateLock.unlock()
            try? SocketIO.writeJSONLine(HelperEvent.ok(message: "已清理已完成/中断任务记录"), to: clientFD)

        case .attachActiveClone:
            stateLock.lock()
            guard let rec = currentJobRecord else {
                stateLock.unlock()
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "当前后台无运行中或待接管的克隆任务。"), to: clientFD)
                return
            }

            if rec.state == .running || rec.state == .paused {
                let sem = DispatchSemaphore(value: 0)
                subscribers[clientFD] = sem
                stateLock.unlock()

                // Replay initial record (recent logs & latest progress) immediately
                do {
                    try SocketIO.writeJSONLine(HelperEvent.jobRecord(rec), to: clientFD)
                    try SocketIO.writeJSONLine(HelperEvent.progress(rec.lastProgress), to: clientFD)
                } catch {
                    stateLock.lock()
                    subscribers.removeValue(forKey: clientFD)
                    stateLock.unlock()
                    return
                }
                // Block this client thread until job completes or client disconnects
                sem.wait()
                return
            }

            let finished = rec.finishedEntry
            stateLock.unlock()
            try? SocketIO.writeJSONLine(HelperEvent.jobRecord(rec), to: clientFD)
            if let entry = finished {
                try? SocketIO.writeJSONLine(HelperEvent.cloneFinished(entry), to: clientFD)
            } else {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "该任务上次因系统重启而中断，未产生完成结果。"), to: clientFD)
            }

        case let .runClone(requestID, job):
            stateLock.lock()
            if activeEngine != nil {
                stateLock.unlock()
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "当前已有正在执行的克隆任务，请等待完成或先取消。"), to: clientFD)
                return
            }
            let engine = CloneEngine()
            let initialRecord = ActiveJobRecord(
                requestID: requestID,
                job: job,
                startedAt: Date(),
                state: .running,
                lastProgress: CloneProgress(phase: .preflight, percent: 0, message: "正在后台启动克隆任务..."),
                recentLogs: ["=== 后台 Root 辅助服务已接管任务：\(job.taskName) ==="]
            )
            activeEngine = engine
            currentJobRecord = initialRecord
            persistJobRecordLocked(initialRecord)

            let callerSem = DispatchSemaphore(value: 0)
            subscribers[clientFD] = callerSem
            lastPersistTime = Date()
            stateLock.unlock()

            // Launch clone in a DETACHED daemon worker thread — survives WindowServer crash, logout, and GUI disconnect!
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                do {
                    let entry = try engine.execute(job: job, dryRun: false) { progress in
                        self.stateLock.lock()
                        if var rec = self.currentJobRecord, rec.requestID == requestID {
                            rec.lastProgress = progress
                            let line = progress.rawLine ?? "[\(progress.phase.displayName)] \(progress.message)"
                            rec.recentLogs.append(line)
                            if rec.recentLogs.count > 800 {
                                rec.recentLogs.removeFirst(rec.recentLogs.count - 800)
                            }
                            self.currentJobRecord = rec
                            // Throttle disk persistence to at most once every 2 seconds
                            let now = Date()
                            if now.timeIntervalSince(self.lastPersistTime) >= 2.0 {
                                self.lastPersistTime = now
                                self.persistJobRecordLocked(rec)
                            }
                        }
                        self.stateLock.unlock()
                        self.broadcastEventToSubscribers(.progress(progress), closeAfter: false)
                    }

                    self.stateLock.lock()
                    if var rec = self.currentJobRecord, rec.requestID == requestID {
                        rec.state = .finished
                        rec.finishedEntry = entry
                        rec.lastProgress = CloneProgress(
                            phase: entry.status == .succeeded ? .completed : (entry.status == .cancelled ? .cancelled : .failed),
                            percent: entry.status == .succeeded ? 100 : rec.lastProgress.percent,
                            message: entry.status == .succeeded ? "后台克隆已完成" : "后台任务结束（状态：\(entry.status.rawValue)）"
                        )
                        self.currentJobRecord = rec
                        self.persistJobRecordLocked(rec)
                    }
                    self.activeEngine = nil
                    self.stateLock.unlock()

                    self.broadcastEventToSubscribers(.cloneFinished(entry), closeAfter: true)
                } catch {
                    let errEntry = RunHistoryEntry(
                        taskID: job.taskID,
                        taskName: job.taskName,
                        mode: job.mode,
                        source: job.sourceRef,
                        target: job.targetRef,
                        startedAt: initialRecord.startedAt,
                        finishedAt: Date(),
                        status: .failed,
                        isDryRun: false,
                        commandPreview: "",
                        exitCode: 1,
                        logOutput: error.localizedDescription
                    )
                    self.stateLock.lock()
                    if var rec = self.currentJobRecord, rec.requestID == requestID {
                        rec.state = .finished
                        rec.finishedEntry = errEntry
                        rec.lastProgress = CloneProgress(phase: .failed, percent: rec.lastProgress.percent, message: error.localizedDescription)
                        self.currentJobRecord = rec
                        self.persistJobRecordLocked(rec)
                    }
                    self.activeEngine = nil
                    self.stateLock.unlock()

                    self.broadcastEventToSubscribers(.error(message: error.localizedDescription), closeAfter: true)
                }
            }

            // Wait until the job finishes or this caller socket drops (dropping does NOT stop the background worker!)
            callerSem.wait()

        case let .pauseClone(requestID):
            stateLock.lock()
            let match = (currentJobRecord?.requestID == requestID) || requestID.isEmpty
            let engine = match ? activeEngine : nil
            stateLock.unlock()

            if let engine = engine, engine.pause() {
                stateLock.lock()
                if var rec = currentJobRecord {
                    rec.state = .paused
                    currentJobRecord = rec
                    persistJobRecordLocked(rec)
                }
                stateLock.unlock()
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: "已暂停正在执行的克隆任务。"), to: clientFD)
            } else {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "当前任务无法暂停或已处于暂停状态。"), to: clientFD)
            }

        case let .resumeClone(requestID):
            stateLock.lock()
            let match = (currentJobRecord?.requestID == requestID) || requestID.isEmpty
            let engine = match ? activeEngine : nil
            stateLock.unlock()

            if let engine = engine, engine.resume() {
                stateLock.lock()
                if var rec = currentJobRecord {
                    rec.state = .running
                    currentJobRecord = rec
                    persistJobRecordLocked(rec)
                }
                stateLock.unlock()
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: "已恢复克隆任务执行。"), to: clientFD)
            } else {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "当前无已暂停的克隆任务。"), to: clientFD)
            }

        case let .cancelClone(requestID):
            stateLock.lock()
            let match = (currentJobRecord?.requestID == requestID) || requestID.isEmpty
            let engine = match ? activeEngine : nil
            stateLock.unlock()

            if let engine = engine {
                engine.cancel()
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: "已发送取消信号给正在执行的任务。"), to: clientFD)
            } else {
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: "当前无匹配的运行中任务。"), to: clientFD)
            }

        case let .deleteSnapshot(volumeDevice, snapshotUUIDOrName):
            let trimmedVol = volumeDevice.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSnap = snapshotUUIDOrName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedVol.isEmpty, !trimmedSnap.isEmpty else {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "卷标识或快照名称不能为空。"), to: clientFD)
                return
            }
            if trimmedSnap.hasPrefix("com.apple.os.update-") {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: "禁止删除 macOS 签名系统卷 (SSV) 启动快照。"), to: clientFD)
                return
            }
            do {
                let out = try discovery.deleteSnapshot(volumeDevice: trimmedVol, snapshotUUIDOrName: trimmedSnap)
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: out.isEmpty ? "快照已删除" : out), to: clientFD)
            } catch {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: error.localizedDescription), to: clientFD)
            }

        case let .mountSnapshot(volumeDevice, snapshotName, mountPoint):
            do {
                let mounted = try discovery.mountSnapshotReadOnly(
                    volumeDevice: volumeDevice,
                    snapshotName: snapshotName,
                    mountPoint: mountPoint
                )
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: mounted), to: clientFD)
            } catch {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: error.localizedDescription), to: clientFD)
            }

        case let .unmountSnapshot(mountPoint):
            do {
                let unmounted = try discovery.unmountSnapshot(mountPoint: mountPoint)
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: unmounted), to: clientFD)
            } catch {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: error.localizedDescription), to: clientFD)
            }

        case let .formatExternalDisk(diskIdentifier, volumeName, filesystem, encryptionPassphrase):
            do {
                let formatService = DiskFormatService(discovery: discovery)
                let out = try formatService.formatExternalDisk(
                    diskIdentifier: diskIdentifier,
                    volumeName: volumeName,
                    filesystem: filesystem,
                    encryptionPassphrase: encryptionPassphrase
                )
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: out.isEmpty ? "格式化完成" : out), to: clientFD)
            } catch {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: error.localizedDescription), to: clientFD)
            }

        case let .installSchedule(task):
            do {
                let url = try scheduler.installSchedule(
                    for: task,
                    cliPath: PrivilegedHelperConstants.helperInstallPath
                )
                try? SocketIO.writeJSONLine(HelperEvent.ok(message: url.path), to: clientFD)
            } catch {
                try? SocketIO.writeJSONLine(HelperEvent.error(message: error.localizedDescription), to: clientFD)
            }

        case let .removeSchedule(taskID):
            scheduler.removeSchedule(for: taskID)
            try? SocketIO.writeJSONLine(HelperEvent.ok(message: "已移除定时计划"), to: clientFD)
        }
    }
}

// MARK: - LaunchDaemon Installer / Uninstaller

public final class PrivilegedHelperInstaller {

    public init() {}

    public func generateDaemonPlistXML() throws -> String {
        let dict: [String: Any] = [
            "Label": PrivilegedHelperConstants.daemonLabel,
            "ProgramArguments": [
                PrivilegedHelperConstants.helperInstallPath,
                "helper-daemon"
            ],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": "\(PrivilegedHelperConstants.logDirectory)/helper.out.log",
            "StandardErrorPath": "\(PrivilegedHelperConstants.logDirectory)/helper.err.log"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Installs and starts `com.folderv.asrcloner.helper` as a root LaunchDaemon.
    /// If not already running as root, prompts the user once via macOS native administrator privileges dialog.
    public func install(sourceBinaryPath: String, authorizedUID: UInt32 = getuid()) throws {
        guard FileManager.default.isExecutableFile(atPath: sourceBinaryPath) else {
            throw PrivilegedHelperError.installFailed("未找到可执行引擎: \(sourceBinaryPath)")
        }

        let plistXML = try generateDaemonPlistXML()
        let config = PrivilegedHelperConfig(authorizedUID: authorizedUID, installedVersion: AsrClonerVersion.current)
        let configData = try JSONEncoder().encode(config)

        let tmpDir = FileManager.default.temporaryDirectory
        let runID = UUID().uuidString
        let tmpPlist = tmpDir.appendingPathComponent("asrcloner-helper-\(runID).plist")
        let tmpConfig = tmpDir.appendingPathComponent("asrcloner-helper-cfg-\(runID).json")
        let tmpScript = tmpDir.appendingPathComponent("asrcloner-install-\(runID).sh")

        try plistXML.write(to: tmpPlist, atomically: true, encoding: .utf8)
        try configData.write(to: tmpConfig)

        let scriptBody = """
        #!/bin/sh
        set -e
        mkdir -p /Library/PrivilegedHelperTools
        mkdir -p \(CommandSpec.shellEscape(PrivilegedHelperConstants.supportDirectory))
        mkdir -p \(CommandSpec.shellEscape(PrivilegedHelperConstants.logDirectory))

        # Stop any existing daemon cleanly (supports macOS 11+ launchctl bootstrap/bootout & legacy load/unload)
        /bin/launchctl bootout system/\(PrivilegedHelperConstants.daemonLabel) 2>/dev/null || /bin/launchctl unload -w \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath)) 2>/dev/null || true

        cp -f \(CommandSpec.shellEscape(sourceBinaryPath)) \(CommandSpec.shellEscape(PrivilegedHelperConstants.helperInstallPath))
        chown root:wheel \(CommandSpec.shellEscape(PrivilegedHelperConstants.helperInstallPath))
        chmod 755 \(CommandSpec.shellEscape(PrivilegedHelperConstants.helperInstallPath))

        cp -f \(CommandSpec.shellEscape(tmpConfig.path)) \(CommandSpec.shellEscape(PrivilegedHelperConstants.configPath))
        chown root:wheel \(CommandSpec.shellEscape(PrivilegedHelperConstants.configPath))
        chmod 644 \(CommandSpec.shellEscape(PrivilegedHelperConstants.configPath))

        cp -f \(CommandSpec.shellEscape(tmpPlist.path)) \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath))
        chown root:wheel \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath))
        chmod 644 \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath))

        /bin/launchctl bootstrap system \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath)) 2>/dev/null || /bin/launchctl load -w \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath))
        """

        try scriptBody.write(to: tmpScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmpScript.path)

        defer {
            try? FileManager.default.removeItem(at: tmpPlist)
            try? FileManager.default.removeItem(at: tmpConfig)
            try? FileManager.default.removeItem(at: tmpScript)
        }

        try runElevatedScript(tmpScript.path)

        // Wait briefly for launchd to start the daemon and bind the Unix socket
        let client = PrivilegedHelperClient()
        for _ in 0..<20 {
            if client.ping() != nil {
                return
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        throw PrivilegedHelperError.installFailed("LaunchDaemon 已写入但未在预期时间内响应连接，请检查 /Library/Logs/AsrCloner/helper.err.log。")
    }

    /// Stops and removes `com.folderv.asrcloner.helper` LaunchDaemon cleanly.
    public func uninstall() throws {
        let tmpScript = FileManager.default.temporaryDirectory
            .appendingPathComponent("asrcloner-uninstall-\(UUID().uuidString).sh")

        let scriptBody = """
        #!/bin/sh
        set -e
        /bin/launchctl bootout system/\(PrivilegedHelperConstants.daemonLabel) 2>/dev/null || /bin/launchctl unload -w \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath)) 2>/dev/null || true
        rm -f \(CommandSpec.shellEscape(PrivilegedHelperConstants.plistPath))
        rm -f \(CommandSpec.shellEscape(PrivilegedHelperConstants.helperInstallPath))
        rm -f \(CommandSpec.shellEscape(PrivilegedHelperConstants.socketPath))
        rm -f \(CommandSpec.shellEscape(PrivilegedHelperConstants.configPath))
        """

        try scriptBody.write(to: tmpScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmpScript.path)
        defer { try? FileManager.default.removeItem(at: tmpScript) }

        try runElevatedScript(tmpScript.path)
    }

    private func runElevatedScript(_ scriptPath: String) throws {
        if CloneEngine.isRunningAsRoot {
            let res = try SystemCommandRunner.run("/bin/sh", arguments: [scriptPath])
            if res.exitCode != 0 {
                throw PrivilegedHelperError.installFailed(res.stderrString.isEmpty ? "退出码 \(res.exitCode)" : res.stderrString)
            }
            return
        }

        let cmd = "/bin/sh \(CommandSpec.shellEscape(scriptPath))"
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
        let res = try SystemCommandRunner.run("/usr/bin/osascript", arguments: ["-e", appleScript])
        if res.exitCode != 0 {
            throw PrivilegedHelperError.installFailed(res.stderrString.isEmpty ? "用户取消或授权失败" : res.stderrString)
        }
    }
}
