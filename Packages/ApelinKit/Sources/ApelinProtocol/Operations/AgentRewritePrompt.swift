import Foundation

/// One turn of a model with no conversation around it: what the Git commit
/// dialog's generate button sends.
///
/// Deliberately not a session. A rewrite is a single answer, it takes no tools,
/// and it must not appear in any conversation's history — an agent session would
/// give it all three of those things and a task to clean up afterwards.
public struct AgentRewritePromptRequest: OperationRequest {
    public typealias Response = AgentRewritePromptResponse
    public static let operation = AppOperation.agentRewritePrompt

    /// What the reader typed, or the text to work on.
    public var text: String
    /// Which account and model to ask. Nil takes the app's current choice, as
    /// a message does.
    public var provider: AgentProvider?
    public var accountID: String?
    public var model: String?
    /// The instructions this turn is given, in place of the shipped prompt
    /// optimization file. The app uses it for a commit message, whose shape
    /// is not a rewrite's; nil keeps the built-in words.
    public var instructions: String?

    public init(
        text: String,
        provider: AgentProvider? = nil,
        accountID: String? = nil,
        model: String? = nil,
        instructions: String? = nil,
    ) {
        self.text = text
        self.provider = provider
        self.accountID = accountID
        self.model = model
        self.instructions = instructions
    }
}

public struct AgentRewritePromptResponse: Codable, Sendable, Equatable {
    /// The rewritten prompt, without the wrapper the model was asked to use.
    public var text: String

    public init(text: String) {
        self.text = text
    }
}

public extension ApelinService {
    /// One turn of a model with no session: the composer's rewrite.
    func agentRewritePrompt(
        text: String,
        provider: AgentProvider?,
        accountID: String? = nil,
        model: String?,
    ) async throws -> AgentRewritePromptResponse {
        try await send(AgentRewritePromptRequest(text: text, provider: provider, accountID: accountID, model: model))
    }

    /// The same turn with instructions of its own: a commit message is asked
    /// for in a shape prompt optimization does not describe.
    func agentRewritePrompt(
        text: String,
        provider: AgentProvider?,
        accountID: String? = nil,
        model: String?,
        instructions: String,
    ) async throws -> AgentRewritePromptResponse {
        try await send(AgentRewritePromptRequest(
            text: text,
            provider: provider,
            accountID: accountID,
            model: model,
            instructions: instructions,
        ))
    }
}
