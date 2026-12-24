import ApelinCore
import Foundation

private actor CatalogReader {
    private var scans = 0
    private var waiting: CheckedContinuation<[Int], Never>?

    func scan() async -> [Int] {
        scans += 1
        if scans == 2 {
            return await withCheckedContinuation { waiting = $0 }
        }
        return [scans]
    }

    var suspended: Bool { waiting != nil }

    func finishOlderScan() {
        waiting?.resume(returning: [2])
        waiting = nil
    }
}

func runProjectCatalogMonitorTests() async throws {
    let reader = CatalogReader()
    let cache = ProjectSummaryCache<Int> { await reader.scan() }
    require(try await cache.load(forceRefresh: false) == [1])
    require(try await cache.load(forceRefresh: false) == [1], "ordinary reads reuse the cache")
    let old = Task { try await cache.load(forceRefresh: true) }
    for _ in 0 ..< 100 {
        if await reader.suspended { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    require(await reader.suspended, "forced refresh must start a new scan")
    require(try await cache.load(forceRefresh: true) == [3])
    await reader.finishOlderScan()
    require(try await old.value == [3], "a superseded scan must return the newer snapshot")
    require(try await cache.load(forceRefresh: false) == [3])
    await cache.invalidate()
    require(try await cache.load(forceRefresh: false) == [4])

    try await withScratch("project-catalog") { scratch in
        let fm = FileManager.default
        let folder = DataFolder(root: scratch.root)
        let files = (0 ..< 18).map { scratch.url("Projects/Existing\($0)/apelin-project.json") }
        for file in files {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        let changes = CatalogChanges()
        let monitor = ProjectCatalogMonitor(folder: folder) { changes.record() }
        defer { withExtendedLifetime(monitor) {} }
        await monitor.synchronizeWatches()
        try scratch.write("Projects/Existing0/README", "unrelated")
        try await Task.sleep(for: .milliseconds(700))
        require(changes.count == 0, "a source file is not a catalog change")

        for (index, file) in files.enumerated() {
            try Data("{\"projectID\":\"\(index)\"}".utf8).write(to: file)
        }
        try await changes.expectCount(1)
        try await Task.sleep(for: .milliseconds(700))
        require(changes.count == 1, "one burst, not one refresh per project")

        let file = files[0]
        try Data("{\"projectID\":\"A\"}".utf8).write(to: file, options: .atomic)
        try await changes.expectCount(2)
        try Data("{\"projectID\":\"B\"}".utf8).write(to: file)
        try await changes.expectCount(3)
        try fm.removeItem(at: file)
        try await changes.expectCount(4)
        try Data("{".utf8).write(to: file)
        try await changes.expectCount(5)
        try Data("{\"projectID\":\"C\"}".utf8).write(to: file)
        try await changes.expectCount(6)
        try scratch.write("Projects/Another/apelin-project.json", "{}")
        try await changes.expectCount(7)
        try await monitor.synchronizeWatches()
        try await Task.sleep(for: .milliseconds(600))
        require(changes.count == 7, "revalidation should not post another change")
    }
}

private final class CatalogChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func record() { lock.withLock { value += 1 } }

    func expectCount(_ expected: Int) async throws {
        for _ in 0 ..< 100 {
            if count >= expected { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        require(count == expected, "expected \(expected) catalog changes, got \(count)")
    }
}
