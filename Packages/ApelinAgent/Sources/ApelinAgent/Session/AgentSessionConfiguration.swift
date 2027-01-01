import enum ApelinProtocol.AgentContextBudget
import struct ApelinProtocol.AgentModelDefaults
import struct ApelinProtocol.AgentModelGroup
import struct ApelinProtocol.AgentModelLimits
import struct ApelinProtocol.AgentModelParameters
import enum ApelinProtocol.AgentModelWireProtocol
import enum ApelinProtocol.AgentReasoningEffort
import enum ApelinProtocol.AgentServiceTier
import enum ApelinProtocol.AgentProvider
import enum ApelinProtocol.AgentToolName
import struct ApelinToolCore.ToolManifestPolicy
import Foundation
import KWWKAgent
import KWWKAI

/// Immutable session settings filled by the host from app preferences and the project record.
struct AgentSessionConfiguration: Sendable {
    var id: String = UUID().uuidString
    var project: ProjectIdentity
    var temporaryID: String?
    var provider: ProviderConfiguration
    var agentProvider: AgentProvider?
    var modelGroup: AgentModelGroup?
    var approval: ApprovalPolicy
    var dataRoot: ApelinDataRoot = .current
    var thinking: ThinkingLevel = .off
    var serviceTier: ServiceTier?
    var modelLimits: AgentModelLimits?
    /// Settings ▸ Preferences ▸ Context Management, as the app has them.
    var modelDefaults: AgentModelDefaults = .init()
    /// The reader's standing instructions (Settings ▸ Agent ▸ Prompt
    /// Injection), which the system prompt carries before anything else;
    /// empty when there are none. What the session opens with: the app's next
    /// prompt can change them for the session's life
    /// (`AgentSession.setPromptInjection`), and the model hears that in the
    /// message's `<system-state>` — this prompt keeps the bytes it opened with.
    var promptInjection: String = ""
    var maxTurns: Int?
    var installRoot: String?
    var systemState: SystemStateSource = .device
    var network: NetworkPath = .system
    var hostRestarted = false
    /// What opened the conversation besides the app or an agent: `wechat` or `qq`.
    var origin: String?
    var toolExtensionPolicy = ToolManifestPolicy()
}

extension AgentModelLimits {
    /// Applies user context window, max output, reasoning, and image overrides to `model` (#68, #91, #121),
    /// capping automatic output at a quarter of a custom window, sending explicit output limits on
    /// wires that omit automatic ones, and enabling `reasoning_effort` on OpenAI-completions hosts
    /// where URL heuristics would otherwise suppress it. A model whose map rules out every level (Trae,
    /// Raccoon) drops it once the user asks for levels, or each choice would clamp to off. Without
    /// `.image` in its input, kwwk sends a line of text in place of each picture.
    func applied(to model: Model) -> Model {
        var model = model
        if let wireAPI, let wire = AgentModelWireProtocol(rawValue: wireAPI) {
            model.api = wire.rawValue
        }
        if let window = contextWindow {
            model.contextWindow = window
            if maxOutputTokens == nil, model.maxTokens > 0, let capped = Self.automaticOutput(model.maxTokens, window: window) {
                model.maxTokens = capped
            }
        }
        if let output = maxOutputTokens {
            model.maxTokens = output
            var compat = model.compat ?? ModelCompat()
            compat.omitsAutomaticOutputLimit = false
            model.compat = compat
        }
        if let reasoning {
            model.reasoning = reasoning
            if reasoning, model.api == "openai-completions", model.compat?.supportsReasoningEffort == nil {
                var compat = model.compat ?? ModelCompat()
                compat.supportsReasoningEffort = true
                model.compat = compat
            }
            if reasoning, supportedThinkingLevels(model).allSatisfy({ $0 == .off }) {
                model.thinkingLevelMap = nil
            }
        }
        // Settings ▸ Models ▸ Model Parameters may choose the levels this
        // model offers. They were only read by the composer and the model
        // list; narrow the runtime model's map so its requests use them too:
        // allowed levels map to the provider's own string (or their name when
        // the catalog had none), every other level is marked unsupported, and
        // kwwk clamps a request to the nearest chosen level.
        if reasoning != false, let requestedEfforts = reasoningEfforts, !requestedEfforts.isEmpty {
            if requestedEfforts.contains(where: { $0 != .off }) {
                model.reasoning = true
                if model.api == "openai-completions", model.compat?.supportsReasoningEffort != true {
                    var compat = model.compat ?? ModelCompat()
                    compat.supportsReasoningEffort = true
                    model.compat = compat
                }
            }
            if model.reasoning {
                let allowed = Set(requestedEfforts)
                var mapped = model.thinkingLevelMap ?? [:]
                for level in AgentReasoningEffort.allCases {
                    let key = level.rawValue
                    let existing: String? = mapped[key] ?? nil
                    let wire: String? = allowed.contains(level)
                        ? existing ?? (level == .off ? "none" : key)
                        : nil
                    mapped.updateValue(wire, forKey: key)
                }
                model.thinkingLevelMap = mapped
            }
        }
        if let images, images != model.input.contains(.image) {
            model.input = images ? model.input + [.image] : model.input.filter { $0 != .image }
        }
        return model
    }

    static func automatic(of model: Model) -> AgentModelLimits {
        AgentModelLimits(
            contextWindow: model.contextWindow > 0 ? model.contextWindow : nil,
            maxOutputTokens: OutputTokenPolicy.automaticLimit(for: model),
            images: model.input.contains(.image),
        )
    }
}

extension AgentModelParameters {
    init(model: Model) {
        var limits = AgentModelLimits.automatic(of: model)
        limits.reasoning = model.reasoning
        self.init(
            limits: limits,
            reasoningEfforts: model.reasoning ? supportedThinkingLevels(model).compactMap { AgentReasoningEffort(rawValue: $0.rawValue) } : [],
            serviceTiers: (model.compat?.serviceTiers ?? []).compactMap { AgentServiceTier(rawValue: $0.rawValue) },
            wireAPI: model.api.isEmpty ? nil : model.api,
        )
    }

    /// Parameters of a catalog row no route resolved to a model: the row's own
    /// figures, with the levels it names and no service tiers or wire protocol.
    init(entry: ModelCatalogIndex.Entry) {
        let limits = AgentModelLimits(
            contextWindow: entry.contextWindow.flatMap { $0 > 0 ? $0 : nil },
            maxOutputTokens: entry.maxTokens.flatMap { $0 > 0 ? $0 : nil },
            reasoning: entry.reasoning,
            images: entry.acceptsImages,
        )
        self.init(
            limits: limits.isAutomatic ? nil : limits,
            reasoningEfforts: entry.reasoningEfforts,
            serviceTiers: nil,
            wireAPI: nil,
        )
    }
}

/// Emits one-shot `<context-usage>` tool-result notes as usage crosses `AgentContextBudget.suggestions`,
/// resetting thresholds whenever usage drops back below them (e.g. after compaction).
struct ContextNote {
    private(set) var told = 0
    static let tag = "context-usage"
    private let automaticPercent: Int

    init(automaticThreshold: Double = AgentContextBudget.automaticCompaction) {
        let threshold = automaticThreshold.isFinite ? min(max(automaticThreshold, 0), 1) : AgentContextBudget.automaticCompaction
        automaticPercent = Int((threshold * 100).rounded())
    }

    mutating func note(percent: Int) -> String? {
        told = AgentContextBudget.suggestions.last { $0 <= percent && $0 <= told } ?? 0
        guard percent < automaticPercent,
              let due = AgentContextBudget.suggestions.last(where: { $0 <= percent }), due > told
        else { return nil }
        told = due
        return Self.text(percent: percent, automaticPercent: automaticPercent)
    }

    static func text(percent: Int, automaticPercent: Int = Int((AgentContextBudget.automaticCompaction * 100).rounded())) -> String {
        let tool = AgentToolName.conversationCompact.rawValue
        return "\n\n<\(tag)>The context is \(percent)% full. At a good stopping point, consider calling \(tool) to save space; at \(automaticPercent)% Apelin compacts it automatically.</\(tag)>"
    }

    static func removing(_ note: String, from content: [ToolResultBlock]) -> [ToolResultBlock] {
        guard case let .text(last)? = content.last, last.text == note else { return content }
        return Array(content.dropLast())
    }

    static func percent(_ usage: AgentContextUsage) -> Int {
        usage.window > 0 ? Int((Double(usage.tokens) * 100 / Double(usage.window)).rounded(.down)) : 0
    }
}
