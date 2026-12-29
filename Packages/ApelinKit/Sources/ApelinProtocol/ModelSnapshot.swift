import ApelinCore
import Darwin
import Foundation

/// Provider metadata only. No URLs, credentials, enabled models or wire settings come from this file.
public struct ModelSnapshot: Sendable {
    public struct Entry: Decodable, Sendable {
        /// The model's display name in models.dev; the id when absent.
        public let name: String?
        public let context, output: Int?
        public let input, efforts: [String]?
        public let reasoning: Bool?
        public let cost: [String: Double]?
    }

    private struct Document: Decodable {
        let generatedAt: Date
        let source: String
        let models: [String: [String: Entry]]
    }

    public let generatedAt: Date
    public let count: Int
    private let models: [String: [String: Entry]]
    private static let file = "models.dev.json"
    private static let maximumBytes = 16 * 1024 * 1024

    /// Every provider and model in the snapshot, keyed as models.dev names them.
    public var entries: [String: [String: Entry]] {
        models
    }

    public func entry(provider: String, id: String) -> Entry? {
        models[provider]?[id]
    }

    private init(_ data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(Document.self, from: data)
        guard document.source == "https://models.dev/api.json", !document.models.isEmpty,
              document.generatedAt.timeIntervalSinceNow <= 86400 else { throw CocoaError(.fileReadCorruptFile) }
        var total = 0
        for (provider, rows) in document.models {
            guard !provider.isEmpty, provider.utf8.count <= 256, !rows.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            for (id, row) in rows {
                guard !id.isEmpty, id.utf8.count <= 1024,
                      row.context != nil || row.output != nil || row.input?.isEmpty == false || row.reasoning != nil,
                      (row.context ?? 1) > 0, (row.output ?? 1) > 0,
                      row.cost?.values.allSatisfy({ $0.isFinite && $0 >= 0 }) != false
                else { throw CocoaError(.fileReadCorruptFile) }
            }
            total += rows.count
        }
        models = document.models
        generatedAt = document.generatedAt
        count = total
    }

    /// A worker may serve many requests. Atomic replacement changes the inode even on a same-size update.
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var last: (device: dev_t, inode: ino_t, size: off_t, modified: timespec, snapshot: ModelSnapshot)?

        func read(in directory: Int32) throws -> ModelSnapshot? {
            let fd = openat(directory, ModelSnapshot.file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd < 0 {
                if errno == ENOENT { return nil }
                throw SafeFile.posixError()
            }
            defer { close(fd) }
            try SafeFile.checkOwnedRegular(fd, checkMode: false, maxBytes: Int64(ModelSnapshot.maximumBytes))
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw SafeFile.posixError() }
            return try lock.withLock {
                if let last, last.device == info.st_dev, last.inode == info.st_ino, last.size == info.st_size,
                   last.modified.tv_sec == info.st_mtimespec.tv_sec, last.modified.tv_nsec == info.st_mtimespec.tv_nsec {
                    return last.snapshot
                }
                let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: ModelSnapshot.maximumBytes + 1) ?? Data()
                guard data.count == info.st_size else { throw CocoaError(.fileReadUnknown) }
                let snapshot = try ModelSnapshot(data)
                last = (info.st_dev, info.st_ino, info.st_size, info.st_mtimespec, snapshot)
                return snapshot
            }
        }
    }

    private static let cache = Cache()

    public static func load(in root: URL) -> ModelSnapshot? {
        guard let directory = try? SafeFile.openDirectory(atPath: root.path) else { return nil }
        defer { close(directory) }
        return try? cache.read(in: directory)
    }

    /// The bundle and network race on first launch; only a strictly newer, complete document can win.
    @discardableResult
    public static func install(_ data: Data, in root: URL) throws -> Bool {
        let incoming = try ModelSnapshot(data)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let directory = try SafeFile.openDirectory(atPath: root.path, missingIsNil: false) else { throw SafeFile.Failure.unsafe }
        defer { close(directory) }
        return try SafeFile.withLock(in: directory, named: ".model-snapshot.lock", checkMode: true) {
            let current: ModelSnapshot?
            do { current = try cache.read(in: directory) }
            catch is DecodingError { current = nil }
            catch CocoaError.fileReadCorruptFile { current = nil }
            if let current, incoming.generatedAt <= current.generatedAt { return false }
            return try SafeFile.writeAtomic(data, named: file, in: directory, prefix: ".model-snapshot-", syncDirectory: true)
        }
    }
}
