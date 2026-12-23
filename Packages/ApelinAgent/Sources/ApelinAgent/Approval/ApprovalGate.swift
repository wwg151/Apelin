import struct ApelinProtocol.AgentQuestionAnswer
import enum ApelinProtocol.AgentQuestionRules
import Foundation
import KWWKAI

enum ApprovalError: Error, Equatable, LocalizedError {
    case unknownRequest, answerDoesNotFit

    var errorDescription: String? {
        if self == .answerDoesNotFit { return "This answer does not fit the question." }
        return "This approval request is no longer waiting for a decision."
    }
}

/// Suspends tool calls waiting for approval; never auto-approves on disconnect.
actor ApprovalGate {
    private var waiting: [String: (request: ApprovalRequest, continuation: CheckedContinuation<ApprovalDecision, Never>)] = [:]
    private var sessionFingerprints: Set<String> = []
    private let emit: @Sendable (AgentSessionEvent) async -> Void

    init(emit: @escaping @Sendable (AgentSessionEvent) async -> Void) {
        self.emit = emit
    }

    var pending: [ApprovalRequest] {
        waiting.values.map(\.request).sorted { $0.id < $1.id }
    }

    func isRemembered(_ fingerprint: String) -> Bool {
        sessionFingerprints.contains(fingerprint)
    }

    func request(_ request: ApprovalRequest, cancellation: CancellationHandle?) async -> ApprovalDecision {
        await emit(.approvalRequested(request))
        let id = request.id
        let registration = cancellation?.onCancel { reason in Task { await self.cancel(id, reason: reason ?? "aborted") } }
        defer { registration?.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if cancellation?.isCancelled == true || Task.isCancelled {
                    continuation.resume(returning: .deny(reason: "aborted"))
                    Task { await self.emit(.approvalResolved(requestID: id, decision: .deny(reason: "aborted"))) }
                    return
                }
                waiting[id] = (request, continuation)
            }
        } onCancel: {
            Task { await self.cancel(id, reason: "aborted") }
        }
    }

    private var answers: [String: AgentQuestionAnswer] = [:]

    func ask(_ prompt: ApprovalRequest, cancellation: CancellationHandle?) async -> AgentQuestionAnswer? {
        guard case .approve = await request(prompt, cancellation: cancellation) else { return nil }
        return answers.removeValue(forKey: prompt.id)
    }

    func resolve(_ id: String, decision: ApprovalDecision, answer: AgentQuestionAnswer? = nil) async throws {
        guard let entry = waiting[id] else { throw ApprovalError.unknownRequest }
        switch (entry.request.detail, decision) {
        case let (.question(question), .approve(.once)):
            guard let answer, AgentQuestionRules.accepts(answer, for: question) else { throw ApprovalError.answerDoesNotFit }
            answers[id] = answer
        case (.question, .approve(.session)): throw ApprovalError.answerDoesNotFit
        default:
            guard answer == nil else { throw ApprovalError.answerDoesNotFit }
        }
        guard await finish(id, decision: decision) else { throw ApprovalError.unknownRequest }
    }

    func cancel(_ id: String, reason: String) async {
        _ = await finish(id, decision: .deny(reason: reason))
    }

    func cancelAll(reason: String) async {
        for id in waiting.keys.sorted() {
            await cancel(id, reason: reason)
        }
    }

    private func finish(_ id: String, decision: ApprovalDecision) async -> Bool {
        guard let entry = waiting.removeValue(forKey: id) else { return false }
        if case .approve(.session) = decision, entry.request.allowsSessionScope {
            sessionFingerprints.insert(entry.request.fingerprint)
        }
        await emit(.approvalResolved(requestID: id, decision: decision))
        entry.continuation.resume(returning: decision)
        return true
    }
}
