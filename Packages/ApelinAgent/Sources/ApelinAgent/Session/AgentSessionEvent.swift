import ApelinProtocol
import Foundation

/// Persisted to `events.jsonl` with a sequence number before delivery so a reattaching app misses nothing.
enum AgentSessionEvent: Sendable, Hashable, Codable {
    case promptSubmitted(text: String, from: String? = nil)
    /// `source` names the chat channel that sent it (`ChatChannel`), kept
    /// with the event so a replayed transcript still marks it.
    case userMessage(id: UUID, text: String, attachments: [AgentAttachment], source: String? = nil)
    case userMessageQueued(id: UUID, text: String, attachments: [AgentAttachment], source: String? = nil)
    case pendingQueue(AgentQueueSnapshot)
    case queuedMessagesDropped(ids: [UUID])
    case titleUpdated(String)
    case modelChanged(provider: AgentProvider?, model: String, reasoningEffort: AgentReasoningEffort? = nil, serviceTier: AgentServiceTier? = nil, modelGroupID: String? = nil)
    case projectNameSuggested(String)
    case workflowStatus(String)
    case steered(text: String)
    case messageStarted
    case messageDiscarded
    case reconnecting
    case waitingForNetwork
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallPreparing
    case messageFinished(text: String)
    // The run total can include a provider correction; only the actual
    // streamed estimate and its delta time belong in the live rate.
    case received(tokens: Int, sample: OutputSample? = nil)
    case replyUsage(input: Int, output: Int, cacheRead: Int, cacheWrite: Int)
    /// How full the conversation's context is, as kwwk measures it for
    /// compaction: what it takes now and what the model in force holds.
    case contextUsage(tokens: Int, window: Int)
    case toolCallStarted(ToolCallRecord)
    case toolCallFinished(ToolResultRecord)
    case approvalRequested(ApprovalRequest)
    case approvalResolved(requestID: String, decision: ApprovalDecision)
    case notice(title: String?, body: String)
    case error(message: String, reason: ApelinError.Reason? = nil)
    case finished(reason: FinishReason)
    case compactionStarted
    case compactionFinished(AgentCompactionResult)
}

enum FinishReason: String, Sendable, Hashable, Codable {
    case completed, aborted, failed
}

struct ToolCallRecord: Sendable, Hashable, Codable {
    var id: String
    var name: String
    var arguments: String
}

struct ToolResultRecord: Sendable, Hashable, Codable {
    var id: String
    var name: String
    var output: String
    var isError: Bool
    var attachments: [AgentAttachment]?
}

struct SessionEventRecord: Sendable, Hashable, Codable {
    var seq: UInt64
    var date: Date
    var event: AgentSessionEvent
}
