import Foundation

/// A single model turn outside the conversation. AgentProvider includes the account.
public struct AgentRewritePromptRequest: OperationRequest {
    public typealias Response = AgentRewritePromptResponse
    public static let operation = AppOperation.agentRewritePrompt
    public let text: String
    public let provider: AgentProvider
    public let model: String?
    public let instructions: String?

    public init(text: String, provider: AgentProvider, model: String?, instructions: String? = nil) {
        self.text = text
        self.provider = provider
        self.model = model
        self.instructions = instructions
    }
}

public struct AgentRewritePromptResponse: Codable, Sendable, Equatable {
    public let text: String
    public init(text: String) { self.text = text }
}
