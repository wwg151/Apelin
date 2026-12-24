import ApelinCore
import Darwin
import Foundation

/// All mutable state lives on `queue`. Watch the folder even before it has
/// a manifest, and the manifest itself for writes that don't touch the folder.
final class ProjectCatalogMonitor: @unchecked Sendable {
    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        private struct Revision: Equatable {
            let size: off_t
            let modifiedSeconds, modifiedNanos, changedSeconds, changedNanos: Int
        }

        private let revision: Revision?
        var isDirectory: Bool { revision == nil }

        init?(_ path: String, directory: Bool) {
            var info = stat()
            guard CanonicalPath.resolve(path) == path, lstat(path, &info) == 0,
                  info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            // Directory timestamps include unrelated writes. Only their identity matters.
            revision = directory ? nil : Revision(
                size: info.st_size,
                modifiedSeconds: Int(info.st_mtimespec.tv_sec), modifiedNanos: Int(info.st_mtimespec.tv_nsec),
                changedSeconds: Int(info.st_ctimespec.tv_sec), changedNanos: Int(info.st_ctimespec.tv_nsec),
            )
        }
    }

    private static let watchBudget = 2 + 64 * 2 // data root, Projects, then folder + manifest pairs
    private let queue = DispatchQueue(label: "wiki.qaq.apelin.projects.monitor", qos: .utility)
    private let rootPath: String
    private let onChange: @Sendable () -> Void
    private var stamps: [String: Stamp] = [:]
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var fallback: DispatchSourceTimer?
    @objc private dynamic var pending = false

    init(folder: DataFolder, onChange: @escaping @Sendable () -> Void) {
        rootPath = folder.root.path
        self.onChange = onChange
    }

    deinit {
        fallback?.cancel()
        sources.values.forEach { $0.cancel() }
    }

    /// Establish the watches before the caller scans, including on foreground
    /// and manual refresh. That scan already covers any missed changes.
    func synchronizeWatches() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.reconcile(notify: false)
                continuation.resume()
            }
        }
    }

    /// A fixed window merges a burst without letting continuous writes defer
    /// a real update indefinitely. No filesystem work runs on the main actor.
    @objc private dynamic func scheduleValidation() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.reconcile(notify: true)
        }
    }

    @objc private dynamic func reconcile(notify: Bool) {
        var next: [String: Stamp] = [:]
        if let root = CanonicalPath.resolve(rootPath), let rootStamp = Stamp(root, directory: true) {
            next[root] = rootStamp
            let projects = root + "/Projects"
            if let catalog = Stamp(projects, directory: true) {
                next[projects] = catalog
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: projects) else {
                    setFallback(true)
                    return
                }
                for name in names.sorted() where ProjectName.validate(name) == nil {
                    let folder = projects + "/" + name
                    guard let directory = Stamp(folder, directory: true) else { continue }
                    next[folder] = directory
                    let file = folder + "/apelin-project.json"
                    next[file] = Stamp(file, directory: false)
                }
            }
        }

        let changed = next != stamps
        for (path, old) in stamps {
            if next[path]?.device != old.device || next[path]?.inode != old.inode {
                sources.removeValue(forKey: path)?.cancel()
            }
        }
        stamps = next
        // Parent paths sort before their children. Reserve the two top-level
        // watches and bound descriptor use even for a large imported tree.
        for path in next.keys.sorted() where sources[path] == nil {
            guard sources.count < Self.watchBudget else { break }
            watch(path)
        }
        setFallback(next.isEmpty || sources.count < next.count)
        if notify, changed { onChange() }
    }

    @objc private dynamic func watch(_ path: String) {
        let descriptor = open(path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .attrib, .revoke], queue: queue,
        )
        // Recheck after registration too: a file may have arrived between
        // enumeration and arming its parent, or changed before open().
        source.setRegistrationHandler { [weak self] in self?.validate(path) }
        source.setEventHandler { [weak self] in self?.validate(path) }
        source.setCancelHandler { close(descriptor) }
        sources[path] = source
        source.resume()
    }

    @objc private dynamic func validate(_ path: String) {
        guard !pending, let old = stamps[path] else { return }
        if Stamp(path, directory: old.isDirectory) != old {
            scheduleValidation()
        } else if old.isDirectory {
            // The data root and a project each have just one relevant child.
            // Only a write to Projects itself needs a membership walk.
            guard let root = CanonicalPath.resolve(rootPath) else { scheduleValidation(); return }
            let projects = root + "/Projects"
            if path == root {
                if Stamp(projects, directory: true) != stamps[projects] { scheduleValidation() }
            } else if path == projects {
                scheduleValidation()
            } else {
                let file = path + "/apelin-project.json"
                if Stamp(file, directory: false) != stamps[file] { scheduleValidation() }
            }
        }
    }

    /// Only poll if a descriptor was unavailable or the budget was exceeded.
    @objc private dynamic func setFallback(_ needed: Bool) {
        guard needed else {
            fallback?.cancel()
            fallback = nil
            return
        }
        guard fallback == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.scheduleValidation() }
        fallback = timer
        timer.resume()
    }
}
