import ApelinProtocol
import Foundation

extension Notification.Name {
    static let composerModelSelectionChanged = Notification.Name("wiki.qaq.apelin.composerModelSelectionChanged")
}

struct ComposerModelSelection: Codable, Equatable {
    var provider: AgentProvider
    var model: String
    var supportedEfforts: [AgentReasoningEffort]
    var supportedTiers: [AgentServiceTier]?

    var effort: AgentReasoningEffort? {
        ComposerModelPreferences.effort.flatMap { supportedEfforts.contains($0) ? $0 : nil }
            ?? AgentModelParameters.defaultEffort(in: supportedEfforts)
    }

    var tier: AgentServiceTier? {
        ComposerModelPreferences.tier.flatMap { (supportedTiers ?? []).contains($0) ? $0 : nil }
    }

    var limits: AgentModelLimits? { limits(in: .standard) }

    func limits(in defaults: UserDefaults) -> AgentModelLimits? {
        var limits = ModelLimitsStore.limits(for: provider, model: model, in: defaults) ?? AgentModelLimits()
        let efforts = ModelLimitsStore.options(for: provider, model: model, in: defaults).efforts
        if !efforts.isEmpty { limits.reasoningEfforts = efforts }
        return limits.isAutomatic ? nil : limits
    }

    /// Levels offered when a model is set to reason but its catalog lists none:
    /// every level except Minimal, which many servers refuse.
    static let customReasoningEfforts = AgentModelParameters.customReasoningEfforts

    /// The levels offered for a listed set, with Minimal left out when the
    /// provider lists it: kwwk lists it for every model whose provider says
    /// nothing of it, and many servers refuse it. An empty or off-only list is
    /// no choice at all.
    static func catalogEfforts(listed: [AgentReasoningEffort]) -> [AgentReasoningEffort] {
        AgentModelParameters.catalogEfforts(listed)
    }

    /// The levels the provider lists for `model`, empty when it lists none to choose. Minimal is left out: kwwk
    /// lists it for every model whose provider says nothing of it, and many servers refuse it.
    static func catalogEfforts(for model: String, in account: AgentAccount, in defaults: UserDefaults = .standard) -> [AgentReasoningEffort] {
        let listed = automaticEfforts(for: model, in: account, in: defaults)
        return catalogEfforts(listed: listed)
    }

    static func supportedEfforts(for model: String, in account: AgentAccount, limits: AgentModelLimits?, in defaults: UserDefaults = .standard) -> [AgentReasoningEffort] {
        let automatic = automaticEfforts(for: model, in: account, in: defaults)
        let custom = ModelLimitsStore.options(for: account.provider, model: model, in: defaults).efforts
        return AgentModelParameters.supportedEfforts(reasoningOverride: limits?.reasoning, custom: custom, automatic: automatic)
    }

    /// Live levels read from the account win over bundled catalog parameters;
    /// legacy effort maps remain the fallback for cached accounts.
    private static func automaticEfforts(for model: String, in account: AgentAccount, in defaults: UserDefaults) -> [AgentReasoningEffort] {
        LiveModelLevels.efforts(for: account.provider, model: model, in: defaults)
            ?? account.modelParameters?[model]?.reasoningEfforts
            ?? account.reasoningEfforts?[model] ?? []
    }

    static func selection(of model: String, in account: AgentAccount, in defaults: UserDefaults = .standard) -> Self {
        let limits = ModelLimitsStore.limits(for: account.provider, model: model, in: defaults)
        let tiers = ModelLimitsStore.options(for: account.provider, model: model, in: defaults).tiers
        return Self(
            provider: account.provider,
            model: model,
            supportedEfforts: supportedEfforts(for: model, in: account, limits: limits, in: defaults),
            supportedTiers: tiers.isEmpty ? (account.modelParameters?[model]?.serviceTiers ?? account.serviceTiers?[model] ?? []) : tiers,
        )
    }

    static func selection(provider: AgentProvider, model: String, in accounts: [AgentAccount]?, defaults: UserDefaults = .standard) -> Self {
        if let account = accounts?.first(where: { $0.provider == provider }) {
            return selection(of: model, in: account, in: defaults)
        }
        let limits = ModelLimitsStore.limits(for: provider, model: model, in: defaults)
        let options = ModelLimitsStore.options(for: provider, model: model, in: defaults)
        let listed = LiveModelLevels.efforts(for: provider, model: model, in: defaults) ?? []
        let efforts = AgentModelParameters.supportedEfforts(
            reasoningOverride: limits?.reasoning, custom: options.efforts, automatic: listed,
        )
        return Self(provider: provider, model: model, supportedEfforts: efforts, supportedTiers: options.tiers)
    }

    static var current: Self? {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        set {
            ComposerModelPreferences.adoptLegacyPicks()
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
            NotificationCenter.default.post(name: .composerModelSelectionChanged, object: nil)
        }
    }

    static func forgetRetiredProvider(in defaults: UserDefaults = .standard) {
        struct Named: Decodable { var provider: String }
        guard let data = defaults.data(forKey: key),
              let named = try? JSONDecoder().decode(Named.self, from: data),
              AgentProvider.retired.contains(where: { $0.name == named.provider })
        else { return }
        ComposerModelPreferences.adoptLegacyPicks(in: defaults)
        defaults.removeObject(forKey: key)
    }

    fileprivate static let key = "composer.modelSelection"
}

enum ComposerModelPreferences {
    private static let effortKey = "composer.reasoningEffort"
    private static let tierKey = "composer.serviceTier"
    private static let standardTier = "standard"

    static var effort: AgentReasoningEffort? {
        get { UserDefaults.standard.string(forKey: effortKey).flatMap(AgentReasoningEffort.init(rawValue:)) ?? legacy(in: .standard)?.effort }
        set {
            UserDefaults.standard.set(newValue?.rawValue, forKey: effortKey)
            NotificationCenter.default.post(name: .composerModelSelectionChanged, object: nil)
        }
    }

    static var tier: AgentServiceTier? {
        get {
            guard let saved = UserDefaults.standard.string(forKey: tierKey) else { return legacy(in: .standard)?.tier }
            return AgentServiceTier(rawValue: saved)
        }
        set {
            UserDefaults.standard.set(newValue?.rawValue ?? standardTier, forKey: tierKey)
            NotificationCenter.default.post(name: .composerModelSelectionChanged, object: nil)
        }
    }

    private struct Legacy: Decodable {
        var effort: AgentReasoningEffort?
        var tier: AgentServiceTier?
    }

    private static func legacy(in defaults: UserDefaults) -> Legacy? {
        defaults.data(forKey: ComposerModelSelection.key).flatMap { try? JSONDecoder().decode(Legacy.self, from: $0) }
    }

    fileprivate static func adoptLegacyPicks(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: effortKey) == nil || defaults.object(forKey: tierKey) == nil,
              let legacy = legacy(in: defaults)
        else { return }
        if defaults.object(forKey: effortKey) == nil, let effort = legacy.effort {
            defaults.set(effort.rawValue, forKey: effortKey)
        }
        if defaults.object(forKey: tierKey) == nil {
            defaults.set(legacy.tier?.rawValue ?? standardTier, forKey: tierKey)
        }
    }
}
