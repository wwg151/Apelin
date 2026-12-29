import ApelinProtocol
import Foundation
import KWWKAI

/// How a catalog entry becomes the model a conversation talks to.
///
/// An endpoint that serves models of its own invention describes every one of
/// them the same way — kwwk's OpenAI-compatible login writes `[.text]`,
/// 131 072 tokens and 32 000 of reply into each — so `cn:deepseek-v4.1-flash`
/// arrives as a text-only model with a 32k reply ceiling. The entry the
/// catalogs hold for the same name knows better, and this is the one place it
/// is written into the model.
extension ModelCatalogIndex.Entry {
    /// The model with this entry's figures written into it. Its own name, API,
    /// provider, address and headers are the endpoint's and stay: only what the
    /// entry knows better changes.
    func adopting(into model: Model) -> Model {
        var adopted = model
        if let contextWindow, contextWindow > 0 {
            adopted.contextWindow = contextWindow
        }
        if model.api != "chatgpt-codex", let maxTokens, maxTokens > 0 {
            adopted.maxTokens = maxTokens
        }
        if let acceptsImages, acceptsImages != model.input.contains(.image) {
            adopted.input = acceptsImages ? model.input + [.image] : model.input.filter { $0 != .image }
        }
        if let reasoning { adopted.reasoning = reasoning }
        if let thinkingLevelMap, !thinkingLevelMap.isEmpty {
            adopted.thinkingLevelMap = thinkingLevelMap
        } else if fromSnapshot, adopted.reasoning, let efforts, !efforts.isEmpty, model.thinkingLevelMap == nil {
            // A missing key means allowed in kwwk, not unsupported. Close the
            // map over the known levels so snapshot-only models cannot send a
            // level the entry did not list. Keep any native wire mapping.
            let levels = Set(efforts.map { $0.lowercased() })
            var mapped: [String: String?] = [:]
            for level in AgentReasoningEffort.allCases {
                mapped.updateValue(levels.contains(level.rawValue) ? level.rawValue : nil, forKey: level.rawValue)
            }
            mapped.updateValue(levels.contains("none") ? "none" : levels.contains("off") ? "off" : nil, forKey: "off")
            if !levels.contains("minimal"), levels.contains("low") { mapped["minimal"] = "low" }
            adopted.thinkingLevelMap = mapped
        }
        return adopted
    }

    /// What the entry says, for the settings page to show beside the app's own
    /// figures.
    var capabilities: AgentModelCapabilities {
        AgentModelCapabilities(
            contextWindow: contextWindow.flatMap { $0 > 0 ? $0 : nil },
            maxTokens: maxTokens.flatMap { $0 > 0 ? $0 : nil },
            acceptsImages: acceptsImages,
            reasoning: reasoning,
            catalogName: id,
            catalogTitle: name,
            catalogProvider: provider,
            source: source,
            reasoningEfforts: reasoningEfforts,
        )
    }

    /// The levels Apelin offers for the model this entry describes: those the
    /// catalog lists, and `off` for a model that thinks before it answers. A
    /// model that does not reason is offered none.
    var reasoningEfforts: [AgentReasoningEffort]? {
        if reasoning == false { return [] }
        guard let efforts else { return nil }
        var levels: [AgentReasoningEffort] = []
        for effort in efforts {
            switch effort.lowercased() {
            case "none": if !levels.contains(.off) { levels.append(.off) }
            default:
                guard let level = AgentReasoningEffort(rawValue: effort.lowercased()),
                      !levels.contains(level)
                else { continue }
                levels.append(level)
            }
        }
        if !levels.isEmpty, !levels.contains(.off) {
            levels.insert(.off, at: 0)
        }
        return levels
    }
}

/// Reads a model against the catalog, then what the app's settings say over
/// it.
enum ModelResolver {
    /// The model a conversation talks to: the catalog entry its name finds.
    static func resolving(_ model: Model, catalogKey: String? = nil) -> Model {
        resolving(
            model,
            catalogKey: catalogKey,
            entry: ModelCatalogIndex.entry(for: model.id, catalogKey: catalogKey),
        )
    }

    /// The same lookup over explicit tables, so matching and adoption are
    /// testable without a device's files behind them.
    static func resolving(
        _ model: Model,
        catalogKey: String?,
        bundled: ModelCatalogIndex.Table,
    ) -> Model {
        resolving(model, catalogKey: catalogKey, bundled: bundled, snapshot: ModelCatalogIndex.Table())
    }

    static func resolving(
        _ model: Model,
        catalogKey: String?,
        bundled: ModelCatalogIndex.Table,
        snapshot: ModelCatalogIndex.Table,
    ) -> Model {
        resolving(
            model,
            catalogKey: catalogKey,
            entry: ModelCatalogIndex.entry(for: model.id, catalogKey: catalogKey, bundled: bundled, snapshot: snapshot),
        )
    }

    static func resolving(_ model: Model, catalogKey: String?, entry: ModelCatalogIndex.Entry?) -> Model {
        guard let entry else { return model }
        var resolved = entry.adopting(into: model)
        // The registered route knows its own ceilings (e.g. Claude's OAuth
        // route). A matching bundled row describes the upstream model, not
        // a license to raise the limits of that already-resolved route.
        if !entry.fromSnapshot, catalogKey?.lowercased() == entry.provider.lowercased(),
           model.provider.lowercased() == entry.provider.lowercased(),
           entry.id.caseInsensitiveCompare(model.id) == .orderedSame {
            resolved.contextWindow = model.contextWindow
            resolved.maxTokens = model.maxTokens
        }
        // An endpoint the catalogs do not key, serving a model under the
        // catalog's own exact name, keeps what it says about images: a
        // stranger serving `deepseek-flash` is not DeepSeek, and an entry
        // found only by that name does not make it one. A name the endpoint
        // composed itself (`cn:deepseek-v4.1-flash`) does denote the model
        // it names, and takes the entry's images with the rest.
        if catalogKey == nil, entry.id.lowercased() == model.id.lowercased() {
            resolved.input = model.input
        }
        return resolved
    }

    /// The entry a model was read as, for the settings page to name.
    static func entry(for id: String, catalogKey: String? = nil) -> ModelCatalogIndex.Entry? {
        ModelCatalogIndex.entry(for: id, catalogKey: catalogKey)
    }
}
