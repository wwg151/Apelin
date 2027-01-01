import Foundation

/// The wire protocol a model may be sent over when its provider serves more
/// than one, or when the user overrides it in Settings ▸ Models ▸ Model
/// Parameters: GitHub Copilot's models, or an OpenAI-compatible endpoint.
public enum AgentModelWireProtocol: String, Codable, Sendable, CaseIterable {
    case openAIResponses = "openai-responses"
    case openAIChatCompletions = "openai-completions"
    case anthropicMessages = "anthropic-messages"
}

public struct AgentModelLimits: Codable, Sendable, Hashable {
    public var contextWindow: Int?
    public var maxOutputTokens: Int?
    public var reasoning: Bool?
    /// Whether images are sent to the model; nil follows what the provider says of it.
    public var images: Bool?
    /// The wire API the model is sent over; nil follows what the provider
    /// resolves the model to. `AgentModelWireProtocol` names the choices.
    public var wireAPI: String?
    /// Model Parameters narrows the levels sent to a model; nil follows the
    /// catalog.
    public var reasoningEfforts: [AgentReasoningEffort]?

    public static let contextWindowRange = 1024 ... 10_000_000
    public static let maxOutputRange = 1 ... 1_000_000
    public static let smallContextWindow = 64000
    public static let smallMaxOutput = 1024
    public static let automaticOutputShare = 4

    public init(contextWindow: Int? = nil, maxOutputTokens: Int? = nil, reasoning: Bool? = nil, images: Bool? = nil, wireAPI: String? = nil, reasoningEfforts: [AgentReasoningEffort]? = nil) {
        self.contextWindow = contextWindow; self.maxOutputTokens = maxOutputTokens; self.reasoning = reasoning; self.images = images
        self.wireAPI = wireAPI
        self.reasoningEfforts = reasoningEfforts
    }

    public var isAutomatic: Bool {
        contextWindow == nil && maxOutputTokens == nil && reasoning == nil && images == nil && wireAPI == nil && reasoningEfforts == nil
    }

    public static func automaticOutput(_ automatic: Int?, window: Int?) -> Int? {
        guard let automatic, let window else { return automatic }
        return min(automatic, max(1, window / automaticOutputShare))
    }

    public enum Problem: Sendable, Hashable { case contextWindowOutOfRange, maxOutputOutOfRange, outputNotBelowWindow }
    public enum Warning: Sendable, Hashable { case smallContextWindow, outputTakesMostOfWindow, smallMaxOutput }

    public func problems(automaticWindow: Int? = nil) -> [Problem] {
        var problems: [Problem] = []
        if let contextWindow, !Self.contextWindowRange.contains(contextWindow) {
            problems.append(.contextWindowOutOfRange)
        }
        if let maxOutputTokens, !Self.maxOutputRange.contains(maxOutputTokens) {
            problems.append(.maxOutputOutOfRange)
        }
        if let maxOutputTokens, let window = contextWindow ?? automaticWindow, maxOutputTokens >= window {
            problems.append(.outputNotBelowWindow)
        }
        return problems
    }

    public func warnings(automaticWindow: Int? = nil) -> [Warning] {
        var warnings: [Warning] = []
        if let contextWindow, contextWindow < Self.smallContextWindow {
            warnings.append(.smallContextWindow)
        }
        if let maxOutputTokens, let window = contextWindow ?? automaticWindow, maxOutputTokens < window, maxOutputTokens > window / 2 {
            warnings.append(.outputTakesMostOfWindow)
        }
        if let maxOutputTokens, maxOutputTokens < Self.smallMaxOutput {
            warnings.append(.smallMaxOutput)
        }
        return warnings
    }

    public var sanitized: AgentModelLimits? {
        var limits = self
        if let window = contextWindow, !Self.contextWindowRange.contains(window) {
            limits.contextWindow = nil
        }
        if let output = maxOutputTokens, !Self.maxOutputRange.contains(output) {
            limits.maxOutputTokens = nil
        }
        if let output = limits.maxOutputTokens, let window = limits.contextWindow, output >= window {
            limits.maxOutputTokens = nil
        }
        if let wireAPI = limits.wireAPI, AgentModelWireProtocol(rawValue: wireAPI) == nil {
            limits.wireAPI = nil
        }
        if let efforts = limits.reasoningEfforts {
            let cleaned = AgentReasoningEffort.allCases.filter { efforts.contains($0) }
            limits.reasoningEfforts = cleaned.isEmpty ? nil : cleaned
        }
        return limits.isAutomatic ? nil : limits
    }
}

public enum AgentContextBudget {
    public static let automaticCompaction = 0.75
    public static let suggestions = [50, 60, 70]
    public static let compactionFloor = 25
}
