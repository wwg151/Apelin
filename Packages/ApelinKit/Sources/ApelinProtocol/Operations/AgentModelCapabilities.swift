import Foundation

/// What a model was read as: the catalog entry a conversation found for it,
/// and the figures that entry gave, so the settings page can show them beside
/// the app's own.
public struct AgentModelCapabilities: Codable, Sendable, Equatable, Hashable {
    /// The window the entry names.
    public var contextWindow: Int?
    /// The reply ceiling the entry names.
    public var maxTokens: Int?
    /// Whether it takes images.
    public var acceptsImages: Bool?
    /// Whether it thinks before it answers.
    public var reasoning: Bool?
    /// The entry's own name, as the catalog spells it: `deepseek-v4.1-flash`.
    public var catalogName: String?
    /// What the catalog calls the model in words, where that is not the id
    /// again: `DeepSeek V4.1 Flash`. The name a list shows; the id stays what a
    /// conversation sends.
    public var catalogTitle: String?
    /// The catalog it came from: a provider key of the one kwwk bundles
    /// (`deepseek`), or `models.dev`'s (`anthropic`).
    public var catalogProvider: String?
    /// `models.dev`, `catalog`, `live`, or `family`: which copy the entry was
    /// read from.
    public var source: String?
    /// The wire API the model routes through (`openai-responses`,
    /// `openai-completions`, `anthropic-messages`, `chatgpt-codex`, ...).
    public var wireAPI: String?
    /// The reasoning levels the entry lists, in its own order, empty when the
    /// model does not reason. Absent from a worker that answered before the
    /// levels travelled with the capabilities.
    public var reasoningEfforts: [AgentReasoningEffort]?

    public init(
        contextWindow: Int? = nil,
        maxTokens: Int? = nil,
        acceptsImages: Bool? = nil,
        reasoning: Bool? = nil,
        catalogName: String? = nil,
        catalogTitle: String? = nil,
        catalogProvider: String? = nil,
        source: String? = nil,
        wireAPI: String? = nil,
        reasoningEfforts: [AgentReasoningEffort]? = nil,
    ) {
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
        self.acceptsImages = acceptsImages
        self.reasoning = reasoning
        self.catalogName = catalogName
        self.catalogTitle = catalogTitle
        self.catalogProvider = catalogProvider
        self.source = source
        self.wireAPI = wireAPI
        self.reasoningEfforts = reasoningEfforts
    }
}
