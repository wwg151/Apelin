import ApelinProtocol
import Foundation
import KWWKAI

/// The catalog a model is read against: kwwk's bundled catalog.
///
/// A provider's own catalog entry is preferred; when it has none, names and
/// vendor-prefixed ids are matched through `ModelIdentity` so a relay model can
/// inherit the figures of the model it names. A missing catalog row leaves the
/// model as kwwk resolved it, never fails a conversation.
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
    }

    private enum SharedIndex {
        static let bundled = ModelCatalogIndex.bundledTable()
    }

    /// The best entry for a model id, preferring `catalogKey` before every
    /// other provider's copy.
    static func entry(for id: String, catalogKey: String? = nil) -> Entry? {
        entry(for: id, catalogKey: catalogKey, bundled: SharedIndex.bundled)
    }

    /// Some entries read over one view of the catalog.
    static func entries(for ids: [String], catalogKey: String? = nil) -> [String: Entry] {
        entries(for: ids, catalogKey: catalogKey, bundled: SharedIndex.bundled)
    }

    /// The lookup over an explicit table, so matching rules are testable
    /// without a device's catalog behind them.
    static func entry(for id: String, catalogKey: String?, bundled: Table) -> Entry? {
        let key = catalogKey?.lowercased()
        // Match official aliases before the cross-provider search can pick a different Flash row.
        let catalogID = key == "deepseek" ? DeepSeekProvider.catalogID(for: id) : id
        if let key, !key.isEmpty {
            if let entry = exact(in: bundled, provider: key, for: catalogID) { return entry }
        }
        if let entry = exact(in: bundled, provider: nil, for: catalogID) { return entry }
        // Strip only clearly delimited relay namespaces. A suffix such as
        // '-mini' or '-preview' may name a different model, not an alias.
        let aliases = ModelIdentity.candidates(catalogID)
        for alias in aliases {
            if let key, let entry = named(in: bundled, provider: key, for: alias) { return entry }
            if let entry = named(in: bundled, provider: nil, for: alias) { return entry }
        }
        return nil
    }

    static func entries(
        for ids: [String],
        catalogKey: String?,
        bundled: Table,
    ) -> [String: Entry] {
        var found: [String: Entry] = [:]
        for id in ids where found[id] == nil {
            if let entry = entry(for: id, catalogKey: catalogKey, bundled: bundled) {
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
        )
    }
}
