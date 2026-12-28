import ApelinProtocol
import Foundation
import KWWKAI

/// The catalogs a model is read against: kwwk's bundled catalog first, then
/// the models.dev snapshot the app installs in the data folder.
///
/// A provider's own catalog entry is preferred; when it has none, names and
/// vendor-prefixed ids are matched through `ModelIdentity` so a relay model can
/// inherit the figures of the model it names. A missing or unreadable snapshot
/// leaves kwwk's catalog as the answer, never fails a conversation.
enum ModelCatalogIndex {
    struct Entry: Sendable, Hashable {
        var id: String
        var provider: String
        var name: String
        var contextWindow: Int
        var maxTokens: Int
        var acceptsImages: Bool
        var reasoning: Bool
        var efforts: [String]
        var thinkingLevelMap: [String: String?]?
        var fromSnapshot: Bool

        var source: String {
            fromSnapshot ? "models.dev" : "catalog"
        }
    }

    private static let shared = SharedIndex()

    /// Tells the lookup which data folder holds `models.dev.json`.
    static func use(root: URL) {
        shared.use(root)
    }

    /// The best entry for a model id, preferring `catalogKey` before every
    /// other provider's copy.
    static func entry(for id: String, catalogKey: String? = nil) -> Entry? {
        entry(for: id, catalogKey: catalogKey, bundled: shared.bundled, snapshot: shared.snapshot())
    }

    /// Several entries read over one view of each table.
    static func entries(for ids: [String], catalogKey: String? = nil) -> [String: Entry] {
        entries(for: ids, catalogKey: catalogKey, bundled: shared.bundled, snapshot: shared.snapshot())
    }

    /// The lookup over two tables, so matching rules are testable without a
    /// device's files behind them.
    static func entry(for id: String, catalogKey: String?, bundled: Table, snapshot: Table) -> Entry? {
        let key = catalogKey?.lowercased()
        // Match official aliases before the cross-provider search can pick a different Flash row.
        let catalogID = key == "deepseek" ? DeepSeekProvider.catalogID(for: id) : id
        let candidates = ModelIdentity.candidates(catalogID)
        guard !candidates.isEmpty else { return nil }
        if let key, !key.isEmpty {
            if let entry = best(in: bundled.byProvider[key] ?? [:], for: candidates)
                ?? bestByName(in: bundled.byProviderName[key] ?? [:], for: candidates)
                ?? best(in: snapshot.byProvider[key] ?? [:], for: candidates)
                ?? bestByName(in: snapshot.byProviderName[key] ?? [:], for: candidates) {
                return entry
            }
        }
        if let entry = best(in: bundled.byID, for: candidates)
            ?? bestByName(in: bundled.byName, for: candidates) {
            return entry
        }
        return best(in: snapshot.byID, for: candidates)
            ?? bestByName(in: snapshot.byName, for: candidates)
    }

    static func entries(
        for ids: [String],
        catalogKey: String?,
        bundled: Table,
        snapshot: Table,
    ) -> [String: Entry] {
        var found: [String: Entry] = [:]
        for id in ids where found[id] == nil {
            if let entry = entry(for: id, catalogKey: catalogKey, bundled: bundled, snapshot: snapshot) {
                found[id] = entry
            }
        }
        return found
    }

    // MARK: - Lookup

    private static func best(in rows: [String: Entry], for candidates: [String]) -> Entry? {
        for candidate in candidates {
            for stretch in ModelIdentity.stretches(candidate) {
                if let entry = rows[stretch] { return entry }
            }
        }
        return nil
    }

    private static func best(in rows: [String: [Entry]], for candidates: [String]) -> Entry? {
        for candidate in candidates {
            for stretch in ModelIdentity.stretches(candidate) {
                if let entries = rows[stretch], let entry = entries.first { return entry }
            }
        }
        return nil
    }

    private static func bestByName(in rows: [String: Entry], for candidates: [String]) -> Entry? {
        for candidate in candidates {
            for stretch in ModelIdentity.stretches(ModelIdentity.normalized(candidate)) {
                if let entry = rows[stretch] { return entry }
            }
        }
        return nil
    }

    private static func bestByName(in rows: [String: [Entry]], for candidates: [String]) -> Entry? {
        for candidate in candidates {
            for stretch in ModelIdentity.stretches(ModelIdentity.normalized(candidate)) {
                if let entries = rows[stretch], let entry = entries.first { return entry }
            }
        }
        return nil
    }

    // MARK: - Tables

    struct Table: Sendable {
        /// Provider key → lowercased model id → entry.
        var byProvider: [String: [String: Entry]] = [:]
        /// Lowercased model id → every provider's entry, best first.
        var byID: [String: [Entry]] = [:]
        /// Provider key → normalized display name → entry.
        var byProviderName: [String: [String: Entry]] = [:]
        /// Normalized display name → every provider's entry, best first.
        var byName: [String: [Entry]] = [:]

        mutating func indexByID() {
            var byID: [String: [Entry]] = [:]
            var byName: [String: [Entry]] = [:]
            for (_, rows) in byProvider {
                for (key, entry) in rows {
                    byID[key, default: []].append(entry)
                    let name = ModelIdentity.normalized(entry.name)
                    if name.count >= ModelIdentity.minimumLength {
                        byName[name, default: []].append(entry)
                    }
                }
            }
            for key in byID.keys {
                byID[key]?.sort { left, right in
                    let named = key.contains(left.provider.lowercased())
                    let otherNamed = key.contains(right.provider.lowercased())
                    if named != otherNamed { return named }
                    return left.provider < right.provider
                }
            }
            for key in byName.keys {
                byName[key]?.sort { left, right in
                    let named = key.contains(left.provider.lowercased())
                    let otherNamed = key.contains(right.provider.lowercased())
                    if named != otherNamed { return named }
                    return left.provider < right.provider
                }
            }
            self.byID = byID
            self.byName = byName
        }
    }

    static func table(_ providers: [(provider: String, models: [(id: String, entry: Entry)])]) -> Table {
        var table = Table()
        for row in providers {
            var rows: [String: Entry] = [:]
            var names: [String: Entry] = [:]
            let provider = row.provider.lowercased()
            for model in row.models {
                rows[model.id.lowercased()] = model.entry
                let name = ModelIdentity.normalized(model.entry.name)
                if name.count >= ModelIdentity.minimumLength, names[name] == nil {
                    names[name] = model.entry
                }
            }
            if !rows.isEmpty {
                table.byProvider[provider] = rows
                table.byProviderName[provider] = names
            }
        }
        table.indexByID()
        return table
    }

    /// kwwk's bundled catalog, as entries.
    static func bundledTable() -> Table {
        var providers: [(provider: String, models: [(id: String, entry: Entry)])] = []
        for provider in ModelsCatalog.providers {
            let models = ModelsCatalog.models(for: provider).map { model in
                (id: model.id, entry: entry(for: model, provider: provider))
            }
            providers.append((provider: provider, models: models))
        }
        return table(providers)
    }

    private static func entry(for model: Model, provider: String) -> Entry {
        Entry(
            id: model.id,
            provider: provider,
            name: model.name,
            contextWindow: model.contextWindow,
            maxTokens: model.maxTokens,
            acceptsImages: model.input.contains(.image),
            reasoning: model.reasoning,
            efforts: supportedThinkingLevels(model).map(\.rawValue),
            thinkingLevelMap: model.thinkingLevelMap,
            fromSnapshot: false,
        )
    }

    /// The models.dev snapshot, as entries.
    static func snapshotTable(_ snapshot: ModelSnapshot) -> Table {
        var providers: [(provider: String, models: [(id: String, entry: Entry)])] = []
        for (provider, models) in snapshot.entries {
            let rows = models.map { id, model in
                (id: id, entry: Entry(
                    id: id,
                    provider: provider,
                    name: model.name ?? id,
                    contextWindow: model.context ?? 0,
                    maxTokens: model.output ?? 0,
                    acceptsImages: (model.input ?? []).contains { $0.lowercased() == "image" },
                    reasoning: model.reasoning ?? false,
                    efforts: model.efforts ?? [],
                    thinkingLevelMap: nil,
                    fromSnapshot: true,
                ))
            }
            providers.append((provider: provider, models: rows))
        }
        return table(providers)
    }
}

// MARK: - The shared copy

private final class SharedIndex: @unchecked Sendable {
    private struct Signature: Equatable {
        let generatedAt: Date
        let count: Int
    }

    let bundled: ModelCatalogIndex.Table
    private let lock = NSLock()
    private var root: URL?
    private var signature: Signature?
    private var table = ModelCatalogIndex.Table()

    init() {
        bundled = ModelCatalogIndex.bundledTable()
    }

    func use(_ root: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard self.root != root else { return }
        self.root = root
        signature = nil
        table = ModelCatalogIndex.Table()
    }

    func snapshot() -> ModelCatalogIndex.Table {
        lock.lock()
        let root = self.root
        lock.unlock()
        guard let root else { return ModelCatalogIndex.Table() }
        guard let snapshot = ModelSnapshot.load(in: root) else {
            lock.lock()
            defer { lock.unlock() }
            signature = nil
            table = ModelCatalogIndex.Table()
            return table
        }
        let next = Signature(generatedAt: snapshot.generatedAt, count: snapshot.count)
        lock.lock()
        defer { lock.unlock() }
        if signature == next { return table }
        let built = ModelCatalogIndex.snapshotTable(snapshot)
        signature = next
        table = built
        return built
    }
}
