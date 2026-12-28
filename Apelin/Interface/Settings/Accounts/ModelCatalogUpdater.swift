import ApelinCore
import ApelinProtocol
import Foundation

/// All scenes share one installation and at most one network check. Only the
/// small summary crosses back to the UI, not the decoded model dictionary.
@MainActor
final class ModelCatalogUpdater {
    static let shared = ModelCatalogUpdater()
    static let didChange = Notification.Name("wiki.qaq.apelin.modelCatalogChanged")
    static let didInstall = Notification.Name("wiki.qaq.apelin.modelCatalogInstalled")

    private enum Key {
        static let automatic = "modelCatalog.automaticUpdates"
        static let checked = "modelCatalog.lastAttempt"
        static let failures = "modelCatalog.consecutiveFailures"
    }

    enum Feedback { case updated, current, failed }

    private let defaults = UserDefaults.standard
    @objc private dynamic var started = false
    private var automaticDownload: Task<CatalogSummary, Error>?
    private(set) var summary: CatalogSummary?
    private(set) var feedback: Feedback?
    @objc private(set) dynamic var busy = true

    private init() {}

    @objc dynamic var automatic: Bool {
        get { defaults.object(forKey: Key.automatic) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Key.automatic)
            if newValue { checkIfNeeded() } else { automaticDownload?.cancel() }
            notify()
        }
    }

    @objc dynamic func start() {
        guard !started else { return }
        started = true
        Task {
            let bundled = await Task.detached(priority: .utility) { CatalogSummary.prepare() }.value
            busy = false
            accept(bundled)
            AccountCatalogCache.shared.warmUp()
            checkIfNeeded()
        }
    }

    @objc dynamic func checkIfNeeded() {
        guard automatic, !busy else { return }
        if let last = defaults.object(forKey: Key.checked) as? Date {
            // Success: 24 hours. Failures: 15 min, 30 min, 1 h, 2 h, 4 h, then 6 h.
            let delays: [TimeInterval] = [86400, 900, 1800, 3600, 7200, 14400, 21600]
            let index = min(max(defaults.integer(forKey: Key.failures), 0), delays.count - 1)
            let elapsed = Date().timeIntervalSince(last)
            if elapsed >= 0, elapsed < delays[index] { return }
        }
        update(manual: false)
    }

    @objc dynamic func update(manual: Bool) {
        guard !busy, manual || automatic else { return }
        busy = true
        feedback = nil
        let work = Task.detached(priority: .utility) { try await CatalogSummary.download() }
        if !manual { automaticDownload = work }
        notify()
        Task {
            let result = await work.result
            automaticDownload = nil
            busy = false
            switch result {
            case let .success(catalog):
                defaults.set(Date(), forKey: Key.checked)
                defaults.removeObject(forKey: Key.failures)
                feedback = catalog.changed ? .updated : .current
                accept(catalog)
            case .failure:
                if !work.isCancelled {
                    defaults.set(Date(), forKey: Key.checked)
                    let previous = defaults.integer(forKey: Key.failures)
                    defaults.set(min(max(previous, 0), 5) + 1, forKey: Key.failures)
                    feedback = .failed
                }
                notify()
            }
        }
    }

    private func accept(_ catalog: CatalogSummary?) {
        summary = catalog
        if catalog?.changed == true {
            AccountCatalogCache.shared.invalidate()
            NotificationCenter.default.post(name: Self.didInstall, object: nil)
        }
        notify()
    }

    @objc private dynamic func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

struct CatalogSummary: Sendable {
    let generatedAt: Date
    let count: Int
    let changed: Bool

    private init?(_ snapshot: ModelSnapshot?, changed: Bool) {
        guard let snapshot else { return nil }
        generatedAt = snapshot.generatedAt
        count = snapshot.count
        self.changed = changed
    }

    private static let limit = 16 * 1024 * 1024

    fileprivate static func prepare() -> Self? {
        if let file = Bundle.main.url(forResource: "models.dev", withExtension: "json"),
           let data = try? Data(contentsOf: file), !data.isEmpty, data.count <= limit,
           let catalog = try? install(data) { return catalog }
        // A missing or invalid bundled resource must not hide an earlier download.
        return Self(ModelSnapshot.load(in: DataFolder.app.root), changed: false)
    }

    /// jsDelivr serves the daily snapshot where raw GitHub is slow or blocked;
    /// raw GitHub is the fallback when the CDN is unavailable.
    private static let sources = [
        URL(string: "https://cdn.jsdelivr.net/gh/wwg151/Apelin@main/Apelin/Resources/models.dev.json")!,
        URL(string: "https://raw.githubusercontent.com/wwg151/Apelin/main/Apelin/Resources/models.dev.json")!,
    ]

    fileprivate static func download() async throws -> Self {
        var lastError: Error = URLError(.unknown)
        for url in sources {
            do {
                return try await download(from: url)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    private static func download(from url: URL) async throws -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              !data.isEmpty, data.count <= limit else { throw URLError(.badServerResponse) }
        return try install(data)
    }

    private static func install(_ data: Data) throws -> Self {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        // ModelSnapshot validates before replacement and keeps a newer installed copy.
        let root = DataFolder.app.root
        let changed = try ModelSnapshot.install(data, in: root)
        guard let summary = Self(ModelSnapshot.load(in: root), changed: changed) else { throw URLError(.cannotDecodeContentData) }
        return summary
    }
}
