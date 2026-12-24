/// A refresh supersedes both the original scan and anyone waiting on it.
/// Keep the disk reader injectable so host tests never touch the app's data.
actor ProjectSummaryCache<Summary: Sendable> {
    private let scan: @Sendable () async throws -> [Summary]
    private var cached: [Summary]?
    private var inFlight: Task<[Summary], Error>?
    private var generation: UInt64 = 0

    init(scan: @escaping @Sendable () async throws -> [Summary]) {
        self.scan = scan
    }

    func invalidate() {
        generation &+= 1
        cached = nil
        inFlight = nil
    }

    func load(forceRefresh: Bool) async throws -> [Summary] {
        if forceRefresh { invalidate() }
        while true {
            if let cached { return cached }
            let startGeneration = generation
            let task = inFlight ?? Task.detached(priority: .userInitiated, operation: scan)
            inFlight = task
            let result = await task.result
            // An older list (or its error) must never reach the sidebar.
            guard generation == startGeneration else { continue }
            if inFlight == task { inFlight = nil }
            let projects = try result.get()
            cached = projects
            return projects
        }
    }
}
