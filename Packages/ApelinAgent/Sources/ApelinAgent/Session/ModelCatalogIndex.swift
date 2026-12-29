import ApelinProtocol
import Foundation
import KWWKAI

/// The catalogs a model is read against: kwwk's bundled catalog and the
/// models.dev snapshot the app installs in the data folder.
///
/// A provider's own catalog entry is preferred; when it has none, names and
/// vendor-prefixed ids are matched through `ModelIdentity` so a relay model can
/// inherit the figures of the model it names. A missing or unreadable snapshot
/// leaves kwwk's catalog as the answer, never fails a conversation.
///
/// Every bundled row is refreshed from models.dev's entry for the same
/// provider and model, keyed accounts included. Fields that kwwk's own
/// overrides explicitly pin keep the bundled value. Other capabilities stay
/// with the bundled row, so a provider's thinking levels and image policy are
/// not replaced by the snapshot.
enum ModelCatalogIndex {
    struct Entry: Sendable, Hashable {
        var id: String
        var provider: String
        var name: String
        var contextWindow: Int?
        var maxTokens: Int?
        var acceptsImages: Bool?
        var reasoning: Bool?
        var efforts: [String]?
        var thinkingLevelMap: [String: String?]?
        var fromSnapshot: Bool = false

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

    /// The lookup over bundled rows only, kept for callers with no snapshot.
    static func entry(for id: String, catalogKey: String?, bundled: Table) -> Entry? {
        entry(for: id, catalogKey: catalogKey, bundled: bundled, snapshot: Table())
    }

    /// The lookup over two tables, so matching rules are testable without a
    /// device's files behind them.
    static func entry(for id: String, catalogKey: String?, bundled: Table, snapshot: Table) -> Entry? {
        let key = catalogKey?.lowercased()
        // Match official aliases before the cross-provider search can pick a different Flash row.
        let catalogID = key == "deepseek" ? DeepSeekProvider.catalogID(for: id) : id
        if let key, !key.isEmpty {
            if let entry = exact(in: bundled, provider: key, for: catalogID) {
                return correcting(entry, in: snapshot, requestedID: catalogID)
            }
            if let entry = exact(in: snapshot, provider: key, for: catalogID) { return entry }
        }
        if let entry = exact(in: bundled, provider: nil, for: catalogID) {
            return correcting(entry, in: snapshot, requestedID: catalogID)
        }
        if let entry = exact(in: snapshot, provider: nil, for: catalogID) { return entry }
        // Strip only clearly delimited relay namespaces. A suffix such as
        // '-mini' or '-preview' may name a different model, not an alias.
        let aliases = ModelIdentity.candidates(catalogID)
        for alias in aliases {
            if let key, let entry = named(in: bundled, provider: key, for: alias) {
                return correcting(entry, in: snapshot, requestedID: alias)
            }
            if let key, let entry = named(in: snapshot, provider: key, for: alias) { return entry }
            if let entry = named(in: bundled, provider: nil, for: alias) {
                return correcting(entry, in: snapshot, requestedID: alias)
            }
            if let entry = named(in: snapshot, provider: nil, for: alias) { return entry }
        }
        return nil
    }

    /// Several entries read over one view of each table.
    static func entries(for ids: [String], catalogKey: String? = nil) -> [String: Entry] {
        entries(for: ids, catalogKey: catalogKey, bundled: shared.bundled, snapshot: shared.snapshot())
    }

    static func entries(for ids: [String], catalogKey: String?, bundled: Table) -> [String: Entry] {
        entries(for: ids, catalogKey: catalogKey, bundled: bundled, snapshot: Table())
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

    private static func exact(in table: Table, provider: String?, for id: String) -> Entry? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let provider { return table.byProvider[provider]?[key] }
        return table.byID[key]?.first
    }

    private static func named(in table: Table, provider: String?, for id: String) -> Entry? {
        if let exact = exact(in: table, provider: provider, for: id) { return exact }
        let key = ModelIdentity.normalized(id)
        if let provider { return table.byProviderName[provider]?[key] }
        return table.byName[key]?.first
    }

    /// Refresh a bundled row's token limits from models.dev's entry for the
    /// same provider and model. This applies to keyed providers as well as
    /// endpoints matched across every provider: the bundled catalog's base
    /// figures can lag behind models.dev, while its explicitly pinned
    /// overrides stay authoritative field by field.
    private static func correcting(_ bundled: Entry, in snapshot: Table, requestedID: String) -> Entry {
        let provider = bundled.provider.lowercased()
        guard let candidate = named(in: snapshot, provider: provider, for: bundled.id)
            ?? named(in: snapshot, provider: provider, for: requestedID),
            candidate.fromSnapshot
        else { return bundled }
        return corrected(bundled, from: candidate)
    }

    /// Replaces each unpinned token limit with a positive snapshot figure,
    /// keeping the bundled row's other capabilities. Marks the row as coming
    /// from models.dev only when at least one figure actually changed.
    private static func corrected(_ bundled: Entry, from snapshot: Entry) -> Entry {
        let pins = ModelCatalogPins.fields(provider: bundled.provider, model: bundled.id)
        var entry = bundled
        var changed = false
        if !pins.contains(.contextWindow), let value = snapshot.contextWindow,
           value > 0, value != bundled.contextWindow {
            entry.contextWindow = value
            changed = true
        }
        if !pins.contains(.maxTokens), let value = snapshot.maxTokens,
           value > 0, value != bundled.maxTokens {
            entry.maxTokens = value
            changed = true
        }
        guard changed else { return bundled }
        entry.fromSnapshot = true
        return entry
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
                    contextWindow: model.context,
                    maxTokens: model.output,
                    acceptsImages: model.input.map { $0.contains { $0.lowercased() == "image" } },
                    reasoning: model.reasoning,
                    efforts: model.efforts,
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
