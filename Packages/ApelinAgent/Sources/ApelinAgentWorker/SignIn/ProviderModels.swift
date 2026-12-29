import ApelinProtocol
import Foundation
import KWWKAI

/// Live rosters kept briefly per signed-in account so resolving a session
/// turn does not fetch the provider's list again each time.
private final class LiveRosterCache: @unchecked Sendable {
    static let shared = LiveRosterCache()
    private let lock = NSLock()
    private var entries: [String: (models: [Model], at: Date)] = [:]

    func kept(for storeID: String) -> [Model]? {
        lock.withLock {
            entries[storeID].flatMap { Date().timeIntervalSince($0.at) < ProviderModels.liveLifetime ? $0.models : nil }
        }
    }

    func store(_ models: [Model], for storeID: String) {
        lock.withLock { entries[storeID] = (models, Date()) }
    }

    func remove(for storeID: String) {
        lock.withLock { entries.removeValue(forKey: storeID) }
    }
}

enum ProviderModels {
    static let signInMethodExtra = "apelinSignInMethod"
    /// How long a live roster read for an account is kept for parameter lookups.
    static let liveLifetime: TimeInterval = 10 * 60

    static func usesAPIKey(_ provider: AgentProvider, credentials: OAuthCredentials) -> Bool {
        if case let .string(method)? = credentials.extras[signInMethodExtra] {
            return method == AgentSignInMethod.apiKey.rawValue
        }
        return provider.signInMethod == .apiKey
    }

    static func isDeepSeek(_ credentials: OAuthCredentials) -> Bool {
        DeepSeekProvider.isOfficial(credentials)
    }

    /// The kwwk model catalog the account's models come from.
    private static func catalogKey(_ provider: AgentProvider, credentials: OAuthCredentials) -> String? {
        if provider.kind == .deepSeek || isDeepSeek(credentials) { return "deepseek" }
        if provider.kind == .openAICompatible { return nil }
        return providerDescriptor(forStoreId: provider.kind.storeID)?.catalogKey
    }

    /// The catalog key for a stored account, including numbered accounts and
    /// relays that speak DeepSeek's models. A custom OpenAI-compatible endpoint
    /// is not a catalog key: its models are matched across every provider.
    static func snapshotCatalogKey(for storeID: String, credentials: OAuthCredentials) -> String? {
        let base = AgentAccountID.base(of: storeID)
        if base == CredentialProviderID.deepSeek || isDeepSeek(credentials) { return "deepseek" }
        if CredentialProviderID.isOpenAICompatible(base) { return nil }
        return providerDescriptor(forStoreId: base)?.catalogKey
    }

    /// What the catalogs say about the models asked for: the entry each one is
    /// read as, the levels it offers and the service tiers it lists. Each model
    /// is read exactly as a session reads it, across providers when the account
    /// is a custom OpenAI-compatible endpoint.
    struct CatalogFacts: Sendable {
        var reasoningEfforts: [String: [AgentReasoningEffort]]
        var capabilities: [String: AgentModelCapabilities]
        var serviceTiers: [String: [AgentServiceTier]] = [:]
    }

    static func catalogFacts(
        _ provider: AgentProvider, credentials: OAuthCredentials, models: [String],
    ) -> CatalogFacts {
        let key = catalogKey(provider, credentials: credentials)
        var efforts: [String: [AgentReasoningEffort]] = [:]
        var tiers: [String: [AgentServiceTier]] = [:]
        if let key {
            for model in ModelsCatalog.models(for: key) {
                if model.reasoning {
                    efforts[model.id] = supportedThinkingLevels(model).compactMap { AgentReasoningEffort(rawValue: $0.rawValue) }
                }
                let catalogTiers = (model.compat?.serviceTiers ?? []).compactMap { AgentServiceTier(rawValue: $0.rawValue) }
                if !catalogTiers.isEmpty {
                    tiers[model.id] = catalogTiers
                }
            }
        }
        let found: [String: ModelCatalogIndex.Entry] = models.isEmpty
            ? [:]
            : ModelCatalogIndex.entries(for: models, catalogKey: key)
        for id in models where efforts[id] == nil {
            efforts[id] = found[id]?.reasoningEfforts
        }
        var capabilities: [String: AgentModelCapabilities] = [:]
        for id in models {
            guard let entry = found[id] else { continue }
            capabilities[id] = entry.capabilities
        }
        return CatalogFacts(reasoningEfforts: efforts, capabilities: capabilities, serviceTiers: tiers)
    }

    static func capabilities(
        _ provider: AgentProvider, credentials: OAuthCredentials, models: [String],
    ) -> [String: AgentModelCapabilities] {
        catalogFacts(provider, credentials: credentials, models: models).capabilities
    }

    private static func entryLimits(_ entry: ModelCatalogIndex.Entry) -> AgentModelLimits {
        AgentModelLimits(
            contextWindow: entry.contextWindow.flatMap { $0 > 0 ? $0 : nil },
            maxOutputTokens: entry.maxTokens.flatMap { $0 > 0 ? $0 : nil },
            reasoning: entry.reasoning,
            images: entry.acceptsImages,
        )
    }

    struct CatalogSummary: Sendable {
        var models: [String]
        var reasoningEfforts: [String: [AgentReasoningEffort]]
        var serviceTiers: [String: [AgentServiceTier]]
        var modelParameters: [String: AgentModelParameters]
    }

    static func catalogSummary(_ provider: AgentProvider, credentials: OAuthCredentials) -> CatalogSummary {
        let key = catalogKey(provider, credentials: credentials)
        let catalogModels = key.map { ModelsCatalog.models(for: $0) } ?? []
        let models = list(catalogModels: catalogModels, credentials: credentials)
        // Each listed model is read exactly as the model list reads it, so a
        // custom endpoint's model or one only models.dev knows carries the
        // levels and tiers its catalog entry names, not just the bundled
        // catalog's rows.
        let facts = catalogFacts(provider, credentials: credentials, models: models)
        let live = WorkBuddyRoster.shared.kept(for: provider.storeID)
        let liveEfforts = live.map(reasoningEfforts(of:)) ?? [:]
        var liveServiceTiers: [String: [AgentServiceTier]] = [:]
        for model in live ?? [] {
            let tiers = (model.compat?.serviceTiers ?? []).compactMap { AgentServiceTier(rawValue: $0.rawValue) }
            if !tiers.isEmpty { liveServiceTiers[model.id] = tiers }
        }
        var parameters: [String: AgentModelParameters] = [:]
        for row in catalogModels {
            parameters[row.id] = AgentModelParameters(model: ModelResolver.resolving(row, catalogKey: key))
        }
        for id in models where parameters[id] == nil {
            if let entry = ModelCatalogIndex.entry(for: id, catalogKey: key) {
                parameters[id] = AgentModelParameters(entry: entry)
            }
        }
        for model in live ?? [] {
            parameters[model.id] = AgentModelParameters(model: model)
        }
        return CatalogSummary(
            models: models,
            reasoningEfforts: facts.reasoningEfforts.merging(liveEfforts) { _, latest in latest },
            serviceTiers: facts.serviceTiers.merging(liveServiceTiers) { _, latest in latest },
            modelParameters: parameters,
        )
    }

    static func list(_ provider: AgentProvider, credentials: OAuthCredentials) -> [String] {
        let catalogModels = catalogKey(provider, credentials: credentials).map { ModelsCatalog.models(for: $0) } ?? []
        return list(catalogModels: catalogModels, credentials: credentials)
    }

    static func reasoningEfforts(_ provider: AgentProvider, credentials: OAuthCredentials) -> [String: [AgentReasoningEffort]] {
        let catalogModels = catalogKey(provider, credentials: credentials).map { ModelsCatalog.models(for: $0) } ?? []
        return reasoningEfforts(provider, catalogModels: catalogModels)
    }

    static func serviceTiers(_ provider: AgentProvider, credentials: OAuthCredentials) -> [String: [AgentServiceTier]] {
        let catalogModels = catalogKey(provider, credentials: credentials).map { ModelsCatalog.models(for: $0) } ?? []
        return serviceTiers(catalogModels: catalogModels)
    }

    private static func list(catalogModels: [Model], credentials: OAuthCredentials) -> [String] {
        var models = catalogModels.map(\.id)
        if case let .string(model)? = credentials.extras[AgentSignInField.defaultModel.rawValue], !model.isEmpty {
            models.removeAll { $0 == model }; models.insert(model, at: 0)
        }
        return models
    }

    private static func reasoningEfforts(_ provider: AgentProvider, catalogModels: [Model]) -> [String: [AgentReasoningEffort]] {
        let live = WorkBuddyRoster.shared.kept(for: provider.storeID).map(reasoningEfforts(of:)) ?? [:]
        return reasoningEfforts(of: catalogModels.filter(\.reasoning)).merging(live) { _, latest in latest }
    }

    /// The levels each model offers, empty for one that does not reason.
    static func reasoningEfforts(of models: [Model]) -> [String: [AgentReasoningEffort]] {
        Dictionary(models.map { model in
            (model.id, model.reasoning ? supportedThinkingLevels(model).compactMap { AgentReasoningEffort(rawValue: $0.rawValue) } : [])
        }) { first, _ in first }
    }

    private static func serviceTiers(catalogModels: [Model]) -> [String: [AgentServiceTier]] {
        Dictionary(uniqueKeysWithValues: catalogModels.compactMap { model in
            let tiers = (model.compat?.serviceTiers ?? []).compactMap { AgentServiceTier(rawValue: $0.rawValue) }
            return tiers.isEmpty ? nil : (model.id, tiers)
        })
    }

    /// The models a browser or device-code sign-in lists. Read from the catalog's rows and never resolved:
    /// resolving primes the token, and a refresh against this copy of the sign-in would spend the saved one.
    static func signInListing(
        _ provider: AgentProvider, credentials: OAuthCredentials,
        limitsFor asked: [String] = [],
        roster: @Sendable (AgentProvider, OAuthCredentials) async -> [Model]? = liveRoster,
    ) async -> AgentModelListResponse {
        let live = await roster(provider, credentials)
        let key = catalogKey(provider, credentials: credentials)
        let rows = live ?? key.map { ModelsCatalog.models(for: $0) } ?? []
        let askedIDs = Array(asked.prefix(AgentModelListRequest.maximumLimitsAsked))
        let listed = list(catalogModels: rows, credentials: credentials)
        var seen: Set<String> = []
        let models = listed.filter { !$0.isEmpty && seen.insert($0).inserted }
        // A provider that answers with its own live list is the first catalog:
        // its figures and levels win over every bundled or downloaded entry, as
        // they do for a session in Luros. Catalog rows adopt the entry they match.
        var resolved: [String: Model] = [:]
        for row in rows {
            resolved[row.id] = live == nil ? ModelResolver.resolving(row, catalogKey: key) : row
        }
        let wanted = models + askedIDs.filter { !seen.contains($0) }
        let facts = catalogFacts(provider, credentials: credentials, models: wanted)
        var limits: [String: AgentModelLimits] = [:]
        var parameters: [String: AgentModelParameters] = [:]
        for id in wanted {
            if let model = resolved[id] {
                limits[id] = AgentModelLimits.automatic(of: model)
                parameters[id] = AgentModelParameters(model: model)
            } else if let entry = ModelCatalogIndex.entry(for: id, catalogKey: key) {
                limits[id] = entryLimits(entry)
                parameters[id] = AgentModelParameters(entry: entry)
            }
        }
        var capabilities = facts.capabilities
        if let live {
            for row in live {
                let levels: [AgentReasoningEffort] = row.reasoning
                    ? supportedThinkingLevels(row).compactMap { AgentReasoningEffort(rawValue: $0.rawValue) }
                    : []
                capabilities[row.id] = AgentModelCapabilities(
                    contextWindow: row.contextWindow > 0 ? row.contextWindow : nil,
                    maxTokens: row.maxTokens > 0 ? row.maxTokens : nil,
                    acceptsImages: row.input.contains(.image),
                    reasoning: row.reasoning,
                    catalogName: row.id,
                    catalogTitle: row.name.isEmpty ? row.id : row.name,
                    catalogProvider: key ?? provider.storeID,
                    source: "live",
                    wireAPI: row.api.isEmpty ? nil : row.api,
                    reasoningEfforts: levels,
                )
            }
        }
        return AgentModelListResponse(
            models: models,
            limits: limits,
            reasoningEfforts: live.map(reasoningEfforts(of:)),
            capabilities: capabilities.isEmpty ? nil : capabilities,
            modelParameters: parameters.isEmpty ? nil : parameters,
        )
    }

    /// The account's own models where the gate lists them; nil where there is no such list or it cannot be read.
    static func liveRoster(_ provider: AgentProvider, credentials: OAuthCredentials) async -> [Model]? {
        let key = provider.storeID
        if let kept = LiveRosterCache.shared.kept(for: key) { return kept }
        let models: [Model]? = if let site = TraeSite.site(id: provider.kind.storeID) {
            try? await TraeModels.fetch(site: site, credentials: credentials)
        } else if provider.kind == .raccoon {
            try? await RaccoonModels.fetch(credentials: credentials)
        } else if let site = WorkBuddySite.site(id: provider.kind.storeID) {
            try? await WorkBuddyRoster.shared.fetch(site: site, credentials: credentials, storeID: provider.storeID)
        } else {
            nil
        }
        guard let models, !models.isEmpty else { return nil }
        LiveRosterCache.shared.store(models, for: key)
        return models
    }

    static func forgetLiveRoster(for provider: AgentProvider) {
        LiveRosterCache.shared.remove(for: provider.storeID)
    }

    /// A keyed account's models, each with the parameters a session resolves
    /// it to. Naming no models lists only what was asked for, without a roster
    /// request or a token exchange of its own.
    static func listing(
        _ provider: AgentProvider, credentials: OAuthCredentials,
        models: [String], asked: [String] = [],
    ) async -> AgentModelListResponse {
        let key = catalogKey(provider, credentials: credentials)
        let listed = models.filter { !$0.isEmpty }
        let askedIDs = Array(asked.prefix(AgentModelListRequest.maximumLimitsAsked))
        let wanted = listed + askedIDs.filter { !listed.contains($0) }
        let facts = catalogFacts(provider, credentials: credentials, models: wanted)
        let manager = OAuthManager(source: DeliveredCredentialSource([provider.storeID: credentials]))
        var limits: [String: AgentModelLimits] = [:]
        var parameters: [String: AgentModelParameters] = [:]
        for id in wanted {
            if let resolved = try? await ProviderRegistration.resolve(storeID: provider.storeID, manager: manager, modelOverride: id, primeToken: false) {
                let model = ModelResolver.resolving(resolved.model, catalogKey: key)
                limits[id] = AgentModelLimits.automatic(of: model)
                parameters[id] = AgentModelParameters(model: model)
            } else if let entry = ModelCatalogIndex.entry(for: id, catalogKey: key) {
                limits[id] = entryLimits(entry)
                parameters[id] = AgentModelParameters(entry: entry)
            }
        }
        return AgentModelListResponse(
            models: listed,
            limits: limits.isEmpty ? nil : limits,
            capabilities: facts.capabilities.isEmpty ? nil : facts.capabilities,
            modelParameters: parameters.isEmpty ? nil : parameters,
        )
    }

    static func automaticLimits(_ provider: AgentProvider, credentials: OAuthCredentials, models: [String]) async -> [String: AgentModelLimits] {
        let manager = OAuthManager(source: DeliveredCredentialSource([provider.storeID: credentials]))
        let key = snapshotCatalogKey(for: provider.storeID, credentials: credentials)
        var limits: [String: AgentModelLimits] = [:]
        for model in models where limits[model] == nil && !model.isEmpty && model.count <= 256 {
            if let resolved = try? await ProviderRegistration.resolve(storeID: provider.storeID, manager: manager, modelOverride: model, primeToken: false) {
                limits[model] = AgentModelLimits.automatic(of: ModelResolver.resolving(resolved.model, catalogKey: key))
            } else if let entry = ModelCatalogIndex.entry(for: model, catalogKey: key) {
                limits[model] = entryLimits(entry)
            }
        }
        return limits
    }

    static func fetch(_ provider: AgentProvider, credentials: OAuthCredentials) async throws -> [String] {
        guard usesAPIKey(provider, credentials: credentials), let request = modelRequest(provider, credentials: credentials) else { return list(provider, credentials: credentials) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200, data.count <= 4 * 1024 * 1024,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = (root["data"] ?? root["models"]) as? [[String: Any]] else { throw ApelinError(.unavailable, "The provider did not return a model list.") }
            let ids = models.compactMap { ($0["id"] ?? $0["name"]) as? String }.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }.filter { !$0.isEmpty && $0.count <= 256 }
            return Array(Set(ids)).sorted()
        } catch is CancellationError { throw CancellationError() }
        catch { throw ApelinError(.unavailable, "Unable to fetch models. You can retry or add a model ID manually.") }
    }

    static func modelRequest(_ provider: AgentProvider, credentials: OAuthCredentials) -> URLRequest? {
        // Nexus uses its bundled catalog, including auto but excluding unsupported -spot routers.
        if provider.kind == .fireworksNexus { return nil }
        // OpenCode keys go only to opencode.ai regardless of any imported baseUrl.
        if let plan = OpenCodePlan.plan(id: provider.kind.storeID) {
            guard let url = URL(string: plan.rootURL + "/v1/models") else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("Bearer \(credentials.access)", forHTTPHeaderField: "Authorization")
            return request
        }
        let configured: String? = if case let .string(value)? = credentials.extras[AgentSignInField.baseURL.rawValue] {
            value
        } else {
            nil
        }
        let defaultURL = provider.keyFields.first { $0.field == .baseURL }?.defaultValue ?? (provider.kind == .openRouter ? "https://openrouter.ai/api/v1" : nil)
        guard let base = configured ?? defaultURL, var url = URLComponents(string: base) else { return nil }
        if url.host?.lowercased() == "api.deepseek.com" {
            url.path = "/models"
        } else if provider.kind == .anthropic {
            let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            url.path = ("/" + path + (path.hasSuffix("v1") ? "/models" : "/v1/models")).replacingOccurrences(of: "//", with: "/")
        } else if [.openAI, .openAICompatible, .openRouter, .deepSeek].contains(provider.kind) {
            var segments = url.path.split(separator: "/")
            if provider.kind == .openAICompatible, segments.last == "responses" {
                segments.removeLast()
            }
            let path = segments.joined(separator: "/")
            url.path = "/" + (path.isEmpty ? "v1" : path) + "/models"
        } else if provider.kind == .google {
            url.path = "/v1beta/models"
        } else {
            return nil
        }
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        if provider.kind == .anthropic, !isDeepSeek(credentials) {
            request.setValue(credentials.access, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if provider.kind == .google {
            request.setValue(credentials.access, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(credentials.access)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}
