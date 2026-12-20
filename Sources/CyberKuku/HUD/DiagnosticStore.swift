import Foundation
import Darwin

/// 用户主动启用的本地诊断会话，限制保存时长与容量；也可读取导出的文件。
actor DiagnosticStore {
    private static let prefix = "hud-diagnostic-"
    private static let maximumLine = 64 * 1024
    private static let maximumFile = 100 * 1024 * 1024
    private static let maximumRecords = 10_000
    private static let duration = 15 * 60 * 1000
    private let directory: URL
    private var handle: FileHandle?
    private var activeURL: URL?
    private var lastSequence: Int?
    private var lastTime: Int?
    private var count = 0
    private var bytes = 0
    private var startedAt: Date?

    enum StoreError: Error {
        case alreadyStarted, notStarted, invalidRecord, limitExceeded, corruptFile, io
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CyberKuku/Diagnostics", isDirectory: true)
    }

    func start() throws -> URL {
        guard handle == nil else { throw StoreError.alreadyStarted }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try rotate()
        let url = directory.appendingPathComponent(Self.prefix + UUID().uuidString + ".jsonl")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw StoreError.io }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        activeURL = url
        lastSequence = nil
        lastTime = nil
        count = 0
        bytes = 0
        startedAt = Date()
        return url
    }

    func append(_ record: HUDRecord) throws {
        guard let handle else { throw StoreError.notStarted }
        guard record.version == 1, record.seq >= 0, record.event.ms >= 0,
              lastSequence.map({ record.seq > $0 }) ?? true,
              lastTime.map({ record.event.ms >= $0 }) ?? true else { throw StoreError.invalidRecord }
        guard count < Self.maximumRecords, record.event.ms <= Self.duration,
              let startedAt, Date().timeIntervalSince(startedAt) <= 15 * 60 else { throw StoreError.limitExceeded }
        var data = try JSONEncoder().encode(record)
        guard data.count <= Self.maximumLine, bytes + data.count + 1 <= Self.maximumFile else { throw StoreError.limitExceeded }
        data.append(0x0a)
        try handle.write(contentsOf: data)
        bytes += data.count
        count += 1
        lastSequence = record.seq
        lastTime = record.event.ms
    }

    func finish() throws {
        guard let handle else { return }
        self.handle = nil
        activeURL = nil
        startedAt = nil
        try handle.close()
        try rotate()
    }

    func latest() throws -> URL? {
        try rotate()
        return try files().sorted { $0.date > $1.date }.first?.url
    }

    func load(_ file: URL) throws -> [HUDRecord] {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw StoreError.io }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= Self.maximumFile else { throw StoreError.corruptFile }
        var result: [HUDRecord] = []
        var pending = Data()
        var total = 0
        while let chunk = try input.read(upToCount: 16 * 1024), !chunk.isEmpty {
            total += chunk.count
            guard total <= Self.maximumFile else { throw StoreError.corruptFile }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0x0a) {
                guard end > 0, end <= Self.maximumLine, result.count < Self.maximumRecords else { throw StoreError.corruptFile }
                let record: HUDRecord
                do { record = try JSONDecoder().decode(HUDRecord.self, from: pending.prefix(upTo: end)) }
                catch { throw StoreError.corruptFile }
                guard record.version == 1, record.seq >= 0, record.event.ms >= 0,
                      record.event.ms <= Self.duration,
                      result.last.map({ record.seq > $0.seq && record.event.ms >= $0.event.ms }) ?? true else { throw StoreError.corruptFile }
                result.append(record)
                pending = Data(pending[pending.index(after: end)...])
            }
            guard pending.count <= Self.maximumLine else { throw StoreError.corruptFile }
        }
        guard pending.isEmpty else { throw StoreError.corruptFile }
        return result
    }

    func removeAll() throws {
        try finish()
        for file in try files() { try FileManager.default.removeItem(at: file.url) }
    }

    private func files() throws -> [(url: URL, date: Date, size: Int)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]).compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix(Self.prefix), name.hasSuffix(".jsonl"),
                  UUID(uuidString: String(name.dropFirst(Self.prefix.count).dropLast(6))) != nil else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            // 枚举可能将 /var 展开为 /private/var，统一使用创建会话时的目录。
            return (directory.appendingPathComponent(name), values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
    }

    private func rotate() throws {
        let files = try files().sorted { $0.date < $1.date }
        var total = files.reduce(0) { $0 + $1.size }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for file in files where file.url.lastPathComponent != activeURL?.lastPathComponent && (file.date < cutoff || total > Self.maximumFile) {
            try FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    /// 所有自测数据都在独立临时目录；不接触默认诊断目录与真实记录。
    static func check(record: HUDRecord) async -> Bool {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("hud-check-" + UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("sessions", isDirectory: true)
        let store = DiagnosticStore(directory: directory)
        defer { try? manager.removeItem(at: root) }
        do {
            // 足够多的行确保读取跨过 16 KiB 分块边界，核对每一条内容与顺序。
            let rows = (0..<512).map { index in
                var row = record
                row.seq = index
                row.event.ms = index * 10
                return row
            }
            let file = try await store.start()
            for row in rows { try await store.append(row) }
            do {
                try await store.append(rows.last!)
                return false
            } catch StoreError.invalidRecord { }
            var backwards = rows.last!
            backwards.seq += 1
            backwards.event.ms = 0
            do {
                try await store.append(backwards)
                return false
            } catch StoreError.invalidRecord { }
            try await store.finish()
            guard try await store.load(file) == rows,
                  (try manager.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0) > 16 * 1024 else { return false }

            // 文件损坏、缺少行尾、空行、序号重复和时间倒退都必须明确拒绝。
            func encoded(_ records: [HUDRecord]) throws -> Data {
                var data = Data()
                for row in records {
                    data.append(try JSONEncoder().encode(row))
                    data.append(0x0a)
                }
                return data
            }
            let invalidFile = root.appendingPathComponent("invalid.jsonl")
            let malformed: [Data] = [
                Data("{broken}\n".utf8),
                Data(try encoded([rows[0]]).dropLast()),
                Data("\n".utf8),
                try encoded([rows[0], rows[0]]),
                try encoded([rows[1], rows[0]])
            ]
            // 时间倒退样例的序号保持递增，避免被序号检查提前拦截。
            var timeBackwards = rows[2]
            timeBackwards.event.ms = 0
            for data in malformed + [try encoded([rows[1], timeBackwards])] {
                try data.write(to: invalidFile)
                do {
                    _ = try await store.load(invalidFile)
                    return false
                } catch StoreError.corruptFile { }
            }

            // 清空仅删除本存储命名规则内的普通文件，保留其他文件及符号链接。
            let unrelated = directory.appendingPathComponent("notes.jsonl")
            let similar = directory.appendingPathComponent(Self.prefix + "not-a-uuid.jsonl")
            let outside = root.appendingPathComponent("outside.jsonl")
            let link = directory.appendingPathComponent(Self.prefix + UUID().uuidString + ".jsonl")
            let marker = Data("必须保留".utf8)
            for url in [unrelated, similar, outside] { try marker.write(to: url) }
            try manager.createSymbolicLink(at: link, withDestinationURL: outside)
            try await store.removeAll()
            guard !manager.fileExists(atPath: file.path),
                  try Data(contentsOf: unrelated) == marker,
                  try Data(contentsOf: similar) == marker,
                  try Data(contentsOf: outside) == marker,
                  try manager.destinationOfSymbolicLink(atPath: link.path) == outside.path else { return false }

            // 轮转删除过期会话，保留近期会话；活动文件即使时间过期也不会被删。
            let expired = try await store.start()
            try await store.append(rows[0])
            try await store.finish()
            let old = Date().addingTimeInterval(-25 * 60 * 60)
            try manager.setAttributes([.modificationDate: old], ofItemAtPath: expired.path)
            let current = try await store.start()
            try await store.append(rows[0])
            guard !manager.fileExists(atPath: expired.path) else { return false }
            try manager.setAttributes([.modificationDate: old], ofItemAtPath: current.path)
            guard try await store.latest() == current,
                  manager.fileExists(atPath: current.path) else { return false }
            try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: current.path)
            try await store.finish()
            guard try await store.latest() == current,
                  try await store.load(current) == [rows[0]] else { return false }
            try await store.removeAll()
            return try await store.latest() == nil
        } catch {
            try? await store.finish()
            return false
        }
    }
}
