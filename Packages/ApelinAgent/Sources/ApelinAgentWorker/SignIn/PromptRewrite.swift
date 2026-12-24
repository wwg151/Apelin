import ApelinProtocol
import Foundation
import KWWKAI

/// One turn of a model with no session: the Git commit dialog's generate
/// button. It takes no tools, writes no history, and is bounded in time.
enum PromptRewrite {
    /// One request describes at most this much text: a staged diff cut to
    /// what one turn is given.
    static let maximumCharacters = 24_000
    static let timeout: Duration = .seconds(60)

    /// What the model is asked when a caller gives no instructions: rewrite
    /// the reader's draft into a clearer prompt without answering it.
    static let defaultInstructions = """
    Rewrite the text below into a clearer, more complete prompt. Keep the writer's language, intent and every concrete detail. Do not answer it and do not add facts that are not there. Reply with only the rewritten text: no quotes, no code fences, no explanation.
    """

    static func rewrite(_ request: AgentRewritePromptRequest, credentials store: any CredentialSource) async throws -> AgentRewritePromptResponse {
        guard let provider = request.provider else {
            throw ApelinError(.badRequest, "Choose a model before generating a message.")
        }
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ApelinError(.badRequest, "There is nothing to work on.") }
        guard text.count <= maximumCharacters else { throw ApelinError(.badRequest, "The text is too long to rewrite.") }
        let storeID = request.accountID ?? provider.storeID
        guard let credentials = try await store.credentials(for: storeID) else {
            throw ApelinError(.notFound, "Sign in to the provider first.")
        }
        let source = DeliveredCredentialSource([storeID: credentials])
        let resolvedModel = request.model
        let instructions = request.instructions.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? defaultInstructions
        let cancellation = CancellationHandle()
        do {
            return try await Deadline.within(timeout) {
                try await withTaskCancellationHandler {
                    let manager = OAuthManager(source: source)
                    guard let resolved = try await ProviderRegistration.resolve(storeID: storeID, manager: manager, modelOverride: resolvedModel) else {
                        throw ApelinError(.badRequest, "The provider could not be configured.")
                    }
                    let auth = try await resolved.authResolver?(resolved.model, nil)
                    let response = try await complete(
                        model: resolved.model,
                        context: Context(
                            systemPrompt: instructions,
                            messages: [.user(UserMessage(text: text))],
                        ),
                        options: StreamOptions(maxTokens: 2048, maxRetryDelayMs: 0, resolvedAuth: auth, cancellation: cancellation, verbose: false),
                    )
                    try Task.checkCancellation()
                    try cancellation.throwIfCancelled()
                    let answer = response.content.compactMap { block -> String? in
                        if case let .text(value) = block { value.text } else { nil }
                    }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !answer.isEmpty else { throw ApelinError(.unavailable, "The model returned an empty message.") }
                    return AgentRewritePromptResponse(text: answer)
                } onCancel: {
                    cancellation.cancel()
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ApelinError {
            throw error
        } catch is Deadline.Exceeded {
            throw ApelinError(.unavailable, "The model provider did not answer in time.")
        } catch {
            // Never echo provider error bodies back to the app: they may carry
            // account details, and the reader can do nothing with them here.
            throw ApelinError(.unavailable, "Unable to reach the model provider. Check the model and your connection, then try again.")
        }
    }
}
