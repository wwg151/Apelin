import Darwin
import Foundation

/// Settings ▸ Storage, in the app: what each area of the data folder costs,
/// and the emptying of the folders no model indexes.
///
/// Every path is resolved and checked inside the data folder before anything
/// is read or removed, the folder itself must be spelled the way the area
/// names it (so a link planted in its place is refused rather than followed),
/// and a walk never follows a symbolic link. The folders holding a model —
/// `Projects`, `Chats`, `sessions`, `SDKs`, `Environment` — are measured here
/// and deleted by the app, one item at a time.
public enum StorageKeeper {
    /// A build folder or a cache entry written this recently may still be in
    /// use.
    public static let recentBuildAge: TimeInterval = 60 * 60

    public struct Failure: Error, LocalizedError, Equatable {
        public let message: String

        public var errorDescription: String? { message }
    }

    /// Everything one area costs, and its children's own sizes when asked.
    public static func measure(
        _ area: StorageArea,
        data: DataFolder,
        installRoot: String,
        children: Bool,
    ) -> StorageUsage {
        do {
            let folders = try roots(area, data: data, installRoot: installRoot)
            var bytes: Int64 = 0
            var files: Int64 = 0
            var entries: [StorageEntry]?
            for folder in folders {
                let walk = try walk(folder)
                bytes += walk.bytes
                files += walk.files
                guard children else { continue }
                entries = (entries ?? []) + (area == .chats ? try chatEntries(folder) : try childEntries(folder))
            }
            return StorageUsage(
                area: area,
                bytes: bytes,
                files: files,
                entries: entries?.sorted { $0.bytes > $1.bytes },
            )
        } catch {
            return StorageUsage(
                area: area,
                failure: (error as? Failure)?.message ?? error.localizedDescription,
            )
        }
    }

    /// Empties one purgeable area and answers what it reclaimed. `now` is
    /// passed in so a test can decide what counts as recent.
    @discardableResult
    public static func purge(
        _ area: StorageArea,
        data: DataFolder,
        installRoot: String = "/",
        now: Date = Date(),
    ) throws -> Int64 {
        guard area.isPurgeable else {
            throw Failure(message: "\(area.rawValue) is not the app's to empty")
        }
        var reclaimed: Int64 = 0
        for folder in try roots(area, data: data, installRoot: installRoot) {
            var metadata = stat()
            guard lstat(folder.path, &metadata) == 0 else { continue }
            guard let directory = try openArea(folder, data: data) else { continue }
            defer { close(directory) }
            for name in try SafeFile.entries(in: directory) {
                if area == .builds, name == ".build-cache" {
                    guard let cache = try SafeFile.openSubdirectory(name, in: directory) else { continue }
                    defer { close(cache) }
                    for project in try SafeFile.entries(in: cache) {
                        reclaimed += try removeChecked(project, in: cache, now: now)
                    }
                    _ = unlinkat(directory, name, AT_REMOVEDIR)
                } else {
                    reclaimed += try removeChecked(name, in: directory, now: area == .builds ? now : nil)
                }
            }
            // Only remove an empty area, never a concurrently added child.
            if let parent = try openArea(folder.deletingLastPathComponent(), data: data) {
                defer { close(parent) }
                _ = unlinkat(parent, folder.lastPathComponent, AT_REMOVEDIR)
            }
        }
        return reclaimed
    }

    /// Empties `sessions/`: every conversation stays readable and loses only
    /// the ability to pick up where it was. Nothing above or beside the folder
    /// is touched, and a link planted in its place is refused rather than
    /// followed.
    @discardableResult
    public static func clearSessions(data: DataFolder) throws -> Int {
        guard let folder = try roots(.sessions, data: data, installRoot: "/").first else { return 0 }
        var metadata = stat()
        guard lstat(folder.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else { return 0 }
        var removed = 0
        guard let directory = try openArea(folder, data: data) else { return 0 }
        defer { close(directory) }
        for child in try SafeFile.entries(in: directory) {
            _ = try removeChecked(child, in: directory, now: nil)
            removed += 1
        }
        return removed
    }

    /// The device's free and total space, as `statfs` on the data folder
    /// answers it.
    public static func disk(at root: URL) -> StorageDisk? {
        var info = statfs()
        guard statfs(root.path, &info) == 0 else { return nil }
        let unit = Int64(info.f_bsize)
        return StorageDisk(
            available: Int64(info.f_bavail) * unit,
            total: Int64(info.f_blocks) * unit,
        )
    }

    // MARK: Roots

    /// The folders one area is made of, each checked to be inside the data
    /// folder and spelled as this app spells it. A data folder that is not
    /// there yet has no areas.
    private static func roots(_ area: StorageArea, data: DataFolder, installRoot: String) throws -> [URL] {
        var rootMetadata = stat()
        guard lstat(data.root.path, &rootMetadata) == 0 else {
            if errno == ENOENT { return [] }
            throw posix("read the data folder")
        }
        guard rootMetadata.st_mode & S_IFMT == S_IFDIR else {
            throw Failure(message: "the data folder is not a folder")
        }
        var names: [String]
        switch area {
        case .builds: names = ["Builds"]
        case .temporary: names = ["Temporary"]
        case .exports: names = ["Exports"]
        case .logs: names = ["Journal", "console/done", "console/out"]
        case .backups: names = ["backups"]
        case .projects: names = ["Projects"]
        case .chats: names = ["Chats"]
        case .sessions: names = ["sessions"]
        case .sdks: names = ["SDKs"]
        case .toolchains: names = ["Environment"]
        }
        let root = try checked(data.root, inside: data.root)
        var folders = try names.map { name in
            let url = data.root.appendingPathComponent(name, isDirectory: true)
            var metadata = stat()
            if lstat(url.path, &metadata) != 0 {
                if errno == ENOENT { return url }
                throw posix("read \(name)")
            }
            guard metadata.st_mode & S_IFMT == S_IFDIR else {
                throw Failure(message: "\(name) is not a folder")
            }
            _ = try checked(url, inside: data.root)
            guard CanonicalPath.resolve(url.path) == root + "/" + name else {
                throw Failure(message: "\(name) leads somewhere else")
            }
            return url
        }
        // A toolchain is unpacked into the bootstrap, not into the data
        // folder: `usr/lib/apelin/toolchains/<id>`. `Environment/` holds only
        // its registry and job records, which is why measuring that alone
        // would answer a few kilobytes.
        if area == .toolchains {
            let base = installRoot.isEmpty ? "/" : installRoot
            let toolchains = URL(fileURLWithPath: base, isDirectory: true)
                .appendingPathComponent("usr/lib/apelin/toolchains", isDirectory: true)
            var metadata = stat()
            if lstat(toolchains.path, &metadata) == 0 {
                let canonicalBase = CanonicalPath.resolve(base) ?? base
                let expected = (canonicalBase.hasSuffix("/") ? canonicalBase : canonicalBase + "/") + "usr/lib/apelin/toolchains"
                guard metadata.st_mode & S_IFMT == S_IFDIR,
                      CanonicalPath.resolve(toolchains.path) == expected
                else {
                    throw Failure(message: "the toolchains folder leads somewhere else")
                }
                folders.append(toolchains)
            }
        }
        return folders
    }

    /// The path as it really is, refused unless it is `root` itself or a
    /// folder directly below it — so a link naming another place does not
    /// become one.
    private static func checked(_ url: URL, inside root: URL) throws -> String {
        guard !url.path.contains("\0") else { throw Failure(message: "the path is not text") }
        guard let rootPath = CanonicalPath.resolve(root.path),
              let path = CanonicalPath.resolve(url.path),
              CanonicalPath.isCanonical(path, inside: rootPath)
        else {
            throw Failure(message: "the path leaves the data folder")
        }
        return path
    }

    // MARK: Walking

    private struct Walk {
        var bytes: Int64 = 0
        var files: Int64 = 0
    }

    /// A folder's cost: every regular file below it, `st_size` for `st_size`.
    /// A symbolic link is neither followed nor counted, and a device, FIFO
    /// or socket is passed over — they hold no bytes of their own.
    private static func walk(_ folder: URL) throws -> (bytes: Int64, files: Int64) {
        var walk = Walk()
        var pending: [String] = [folder.path]
        while let path = pending.popLast() {
            for child in try children(ofPath: path) {
                var metadata = stat()
                guard lstat(child, &metadata) == 0 else { continue }
                switch metadata.st_mode & S_IFMT {
                case S_IFDIR: pending.append(child)
                case S_IFREG:
                    walk.bytes += Int64(metadata.st_size)
                    walk.files += 1
                default: continue
                }
            }
        }
        return (walk.bytes, walk.files)
    }

    /// What one entry costs: a regular file its own size, a folder everything
    /// below it, anything else nothing.
    private static func cost(_ url: URL) -> (bytes: Int64, files: Int64) {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { return (0, 0) }
        switch metadata.st_mode & S_IFMT {
        case S_IFREG: return (Int64(metadata.st_size), 1)
        case S_IFDIR: return (try? walk(url)) ?? (0, 0)
        default: return (0, 0)
        }
    }

    /// Each folder directly below `folder`, by its own size, largest first.
    private static func childEntries(_ folder: URL) throws -> [StorageEntry] {
        try children(of: folder).compactMap { child in
            var metadata = stat()
            guard lstat(child.path, &metadata) == 0 else { return nil }
            let walk = cost(child)
            return StorageEntry(
                name: child.lastPathComponent,
                bytes: walk.bytes,
                files: walk.files,
            )
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Conversations, one entry per id: the record and its event log are one
    /// conversation, counted together.
    private static func chatEntries(_ folder: URL) throws -> [StorageEntry] {
        var sizes: [String: (bytes: Int64, files: Int64)] = [:]
        for child in try children(of: folder) {
            var metadata = stat()
            guard lstat(child.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { continue }
            let name = child.lastPathComponent
            let id = name.hasSuffix(".events.jsonl") ? String(name.dropLast(".events.jsonl".count)) : String(name.dropLast(".json".count))
            var size = sizes[id] ?? (0, 0)
            size.bytes += Int64(metadata.st_size)
            size.files += 1
            sizes[id] = size
        }
        return sizes.map { StorageEntry(name: $0.key, bytes: $0.value.bytes, files: $0.value.files) }
            .sorted { $0.bytes > $1.bytes }
    }

    private static func openArea(_ folder: URL, data: DataFolder) throws -> Int32? {
        let base = CanonicalPath.components(data.root.path)
        let parts = CanonicalPath.components(folder.path)
        guard parts.starts(with: base), !parts.contains(".."),
              let root = try SafeFile.openDirectory(atPath: data.root.path) else { return nil }
        var fd = root
        var transfer = false
        defer { if !transfer { close(fd) } }
        for part in parts.dropFirst(base.count) {
            guard let next = try SafeFile.openSubdirectory(String(part), in: fd) else { return nil }
            close(fd)
            fd = next
        }
        transfer = true
        return fd
    }

    // Preflight the whole build before touching any sibling of a recent file.
    private static func removeChecked(_ name: String, in parent: Int32, now: Date?) throws -> Int64 {
        if let now, try visit(name, in: parent, now: now, removing: false) == nil { return 0 }
        return try visit(name, in: parent, now: now, removing: true) ?? 0
    }

    private static func visit(_ name: String, in parent: Int32, now: Date?, removing: Bool) throws -> Int64? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !CanonicalPath.containsNUL(name) else { throw SafeFile.Failure.unsafe }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return 0 }
            throw posix("inspect storage entry")
        }
        if let now, isRecent(info, now: now) { return nil }
        let kind = info.st_mode & S_IFMT
        var bytes: Int64 = 0
        if kind == S_IFDIR {
            guard let fd = try SafeFile.openSubdirectory(name, in: parent) else { return 0 }
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { throw SafeFile.Failure.unsafe }
            for child in try SafeFile.entries(in: fd) {
                guard let amount = try visit(child, in: fd, now: now, removing: removing) else { return nil }
                bytes += amount
            }
        } else if kind == S_IFREG {
            bytes = Int64(info.st_size)
        } else if kind != S_IFLNK {
            throw SafeFile.Failure.unsafe
        }
        if removing {
            var current = stat()
            guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == info.st_dev, current.st_ino == info.st_ino else { throw SafeFile.Failure.unsafe }
            if kind != S_IFDIR, let now, isRecent(current, now: now) { return nil }
            guard unlinkat(parent, name, kind == S_IFDIR ? AT_REMOVEDIR : 0) == 0 else { throw posix("remove storage entry") }
        }
        return bytes
    }

    private static func isRecent(_ metadata: stat, now: Date) -> Bool {
        let written = Date(
            timeIntervalSince1970: TimeInterval(metadata.st_mtimespec.tv_sec)
                + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000,
        )
        return now.timeIntervalSince(written) < recentBuildAge
    }

    // MARK: Directory listing

    private static func children(of folder: URL) throws -> [URL] {
        var metadata = stat()
        guard lstat(folder.path, &metadata) == 0 else { return [] }
        guard metadata.st_mode & S_IFMT == S_IFDIR else {
            throw Failure(message: "\(folder.lastPathComponent) is not a folder")
        }
        return try children(ofPath: folder.path).map { URL(fileURLWithPath: $0) }
    }

    /// The entries of one directory, by full path. Reading one that is gone
    /// or unreadable answers nothing rather than an error: a folder may be
    /// removed by the app while this walks it.
    private static func children(ofPath path: String) throws -> [String] {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else { return [] }
        guard metadata.st_mode & S_IFMT == S_IFDIR else { return [] }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return [] }
        return names.filter { $0 != "." && $0 != ".." }.map { path + "/" + $0 }
    }

    private static func posix(_ action: String) -> Failure {
        let code = errno
        return Failure(message: "could not \(action): \(String(cString: strerror(code)))")
    }
}
