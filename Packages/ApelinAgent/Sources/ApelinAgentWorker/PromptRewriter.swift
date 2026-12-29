import ApelinProtocol
import Foundation
import KWWKAI

enum PromptRewriter {
    static func instructions(home: URL, installRoot: String) throws -> String {
        let shipped = URL(fileURLWithPath: installRoot, isDirectory: true).appendingPathComponent("usr/share/apelin")
        for directory in [ApelinDataRoot(home: home).url, shipped] {
            let url = directory.appendingPathComponent("PromptOptimization.md")
            if let text = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        throw ApelinError(.unavailable, "The prompt optimization instructions are missing from this install.")
    }

    static func rewrite(_ request: AgentRewritePromptRequest, home: URL, installRoot: String, credentials: any CredentialSource) async throws -> AgentRewritePromptResponse {
        let draft = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { throw ApelinError(.badRequest, "There is nothing to rewrite.") }
        let given = request.instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = given.isEmpty ? try instructions(home: home, installRoot: installRoot) : given
        let configuration = try AgentWorker.provider(AgentOpenRequest(provider: request.provider, model: request.model))
        let preferences = try? ModelCatalogPreferences.loadState(in: ApelinDataRoot(home: home).url)
        let initial = request.model.flatMap { Self.savedLimits(for: request.provider, model: $0, in: preferences) }
        let cancellation = CancellationHandle()
        return try await Deadline.within(.seconds(45)) {
            try await withTaskCancellationHandler {
                var resolved = try await ProviderResolver.resolve(
                    configuration, credentials: credentials, wireAPI: initial?.wireAPI,
                )
                let saved: AgentModelLimits?
                if request.model == nil {
                    saved = Self.savedLimits(for: request.provider, model: resolved.model.id, in: preferences)
                    if let wire = saved?.wireAPI, wire != initial?.wireAPI {
                        resolved = try await ProviderResolver.resolve(
                            configuration, credentials: credentials, wireAPI: wire,
                        )
                    }
                } else {
                    saved = initial
                }
                let model = saved?.applied(to: resolved.model) ?? resolved.model
                let auth = try await resolved.authResolver?(model, nil)
                try Task.checkCancellation()
                let answer = try await complete(
                    model: model,
                    context: Context(systemPrompt: prompt, messages: [.user(UserMessage(text: String(draft.prefix(12000))))]),
                    options: StreamOptions(maxTokens: 2048, maxRetryDelayMs: 0, resolvedAuth: auth, cancellation: cancellation, verbose: false),
                )
                try Task.checkCancellation()
                guard answer.stopReason == .stop || answer.stopReason == .length else {
                    throw ApelinError(.unavailable, "The model did not answer the rewrite.")
                }
                let text = answer.content.compactMap { block -> String? in
                    if case let .text(value) = block { return value.text }
                    return nil
                }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                let result = unfenced(text)
                guard !result.isEmpty else { throw ApelinError(.unavailable, "The model returned nothing to use.") }
                return AgentRewritePromptResponse(text: result)
            } onCancel: {
                cancellation.cancel()
            }
        }
    }

    private static func savedLimits(
        for provider: AgentProvider, model: String, in preferences: ModelCatalogPreferences.State?,
    ) -> AgentModelLimits? {
        preferences?.entry(for: provider)?.limits?[model]?.sanitized
    }

    private static func unfenced(_ text: String) -> String {
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count >= 6 else { return text }
        var inner = text.dropFirst(3).dropLast(3)
        if let newline = inner.firstIndex(where: \.isNewline), inner[..<newline].allSatisfy(\.isLetter) {
            inner = inner[inner.index(after: newline)...]
        }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
