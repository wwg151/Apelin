import Foundation

public enum ApprovalMode: String, Codable, Sendable {
    case relaxed, confirm, full
    public var asks: Bool {
        self == .confirm
    }
}

public enum ApprovalDecision: String, Codable, Sendable { case approve, deny }
public enum ApprovalScope: String, Codable, Sendable { case once, session }

public struct AgentSessionSummary: Codable, Sendable, Equatable {
    public var sessionID: String
    public var task: TaskHandle
    public var projectID: String?
    public var projectName: String?
    public var title: String?
    public var state: TaskState
    public var updatedAt: Date
    public var parentSessionID: String?
    /// What opened it besides the app or an agent: `wechat` or `qq` for a
    /// conversation a chat channel opened (`AgentOpenRequest.origin`).
    public var origin: String?
    public var provider: AgentProvider?
    public var model: String?
    public var reasoningEffort: AgentReasoningEffort?
    public var serviceTier: AgentServiceTier?
    public var modelGroupID: String?

    public init(
        sessionID: String, task: TaskHandle, projectID: String? = nil, projectName: String? = nil,
        title: String? = nil, state: TaskState, updatedAt: Date, parentSessionID: String? = nil,
        origin: String? = nil,
        provider: AgentProvider? = nil, model: String? = nil,
        reasoningEffort: AgentReasoningEffort? = nil, serviceTier: AgentServiceTier? = nil,
        modelGroupID: String? = nil,
    ) {
        self.sessionID = sessionID; self.task = task; self.projectID = projectID; self.projectName = projectName
        self.title = title; self.state = state; self.updatedAt = updatedAt; self.parentSessionID = parentSessionID
        self.origin = origin
        self.provider = provider; self.model = model; self.reasoningEffort = reasoningEffort; self.serviceTier = serviceTier
        self.modelGroupID = modelGroupID
    }
}

public enum AgentConversations {
    public static let maximumOpenChildren = 6
    public static let maximumDepth = 2
    public static let openedEventKind = "conversationOpened"
}

public enum ApelinLink {
    public static let scheme = "apelin"
    public static func conversation(_ sessionID: String) -> String {
        "\(scheme)://conversation/\(sessionID)"
    }

    public static func project(_ projectID: String) -> String {
        "\(scheme)://project/\(projectID)"
    }
}

public enum AgentProvider: Hashable, Sendable {
    case githubCopilot, anthropic, anthropicOAuth, openAICompatible
    case openAICodex, cursor, devin, kiro, qoder, qoderCN, workBuddy, workBuddyAI
    case trae, traeIntl, raccoon, kimiCoding, kimiCodingGlobal, xai, googleAIUltra, zai, zaiCodingCN, openRouter
    case openAI, google, deepSeek, fireworksNexus, openCodeGo, openCodeZen
    case openAICompatibleEndpoint(Int)
    // Account identity travels with the provider, including queued prompts and saved defaults.
    indirect case account(AgentProvider, Int)
}

/// The same suffix is used on wire provider names and credential store IDs.
/// Do not accept aliases such as #02, nested IDs, or explicit #1.
public enum AgentAccountID {
    public static let maximum = 9

    public static func extra(_ base: String, _ number: Int) -> String {
        "\(base)#\(number)"
    }

    public static func number(of id: String) -> Int? {
        guard let separator = id.firstIndex(of: "#"), separator != id.startIndex else { return nil }
        let suffix = id[id.index(after: separator)...]
        guard let number = Int(suffix), (2 ... maximum).contains(number), suffix == String(number) else { return nil }
        return number
    }

    public static func base(of id: String) -> String {
        guard number(of: id) != nil, let separator = id.firstIndex(of: "#") else { return id }
        return String(id[..<separator])
    }
}

extension AgentProvider: RawRepresentable, Codable, CaseIterable {
    public static let endpointNumbers = 2 ... 99
    private static let endpointPrefix = "openAICompatible."

    public static let allCases: [AgentProvider] = [
        .githubCopilot, .anthropic, .anthropicOAuth, .openAICompatible, .openAICodex, .cursor, .devin, .kiro,
        .qoder, .qoderCN, .workBuddy, .workBuddyAI, .trae, .traeIntl, .raccoon, .kimiCoding, .kimiCodingGlobal,
        .xai, .googleAIUltra, .zai, .zaiCodingCN, .openRouter, .openAI, .google, .deepSeek, .fireworksNexus, .openCodeGo, .openCodeZen,
    ]
    private static let byName = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })

    public var rawValue: String {
        switch self {
        case .githubCopilot: "githubCopilot"
        case .anthropic: "anthropic"
        case .anthropicOAuth: "anthropicOAuth"
        case .openAICompatible: "openAICompatible"
        case .openAICodex: "openAICodex"
        case .cursor: "cursor"
        case .devin: "devin"
        case .kiro: "kiro"
        case .qoder: "qoder"
        case .qoderCN: "qoderCN"
        case .workBuddy: "workBuddy"
        case .workBuddyAI: "workBuddyAI"
        case .trae: "trae"
        case .traeIntl: "traeIntl"
        case .raccoon: "raccoon"
        case .kimiCoding: "kimiCoding"
        case .kimiCodingGlobal: "kimiCodingGlobal"
        case .xai: "xai"
        case .googleAIUltra: "googleAIUltra"
        case .zai: "zai"
        case .zaiCodingCN: "zaiCodingCN"
        case .openRouter: "openRouter"
        case .openAI: "openAI"
        case .google: "google"
        case .deepSeek: "deepSeek"
        case .fireworksNexus: "fireworksNexus"
        case .openCodeGo: "openCodeGo"
        case .openCodeZen: "openCodeZen"
        case let .openAICompatibleEndpoint(number): Self.endpointPrefix + String(number)
        case let .account(provider, number): AgentAccountID.extra(provider.rawValue, number)
        }
    }

    public init?(rawValue: String) {
        if let fixed = Self.byName[rawValue] {
            self = fixed; return
        }
        if let number = AgentAccountID.number(of: rawValue),
           let primary = Self.byName[AgentAccountID.base(of: rawValue)] {
            self = .account(primary, number); return
        }
        guard rawValue.hasPrefix(Self.endpointPrefix),
              let number = Int(rawValue.dropFirst(Self.endpointPrefix.count)),
              Self.endpointNumbers.contains(number),
              Self.endpointPrefix + String(number) == rawValue
        else { return nil }
        self = .openAICompatibleEndpoint(number)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let provider = Self(rawValue: name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown provider \(name)")
        }
        self = provider
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct RetiredAgentProvider: Sendable, Equatable {
    public var name: String
    public var storeID: String
    public init(name: String, storeID: String) {
        self.name = name; self.storeID = storeID
    }
}

public extension AgentProvider {
    static let retired: [RetiredAgentProvider] = [
        RetiredAgentProvider(name: "antigravity", storeID: "antigravity"),
        RetiredAgentProvider(name: "antigravity", storeID: "agy"),
    ]

    /// Strip only account identity. A separately configured endpoint stays distinct.
    var primary: AgentProvider {
        if case let .account(provider, _) = self { return provider }
        return self
    }

    /// For provider capabilities only, never for storage or selection.
    var kind: AgentProvider {
        if case .openAICompatibleEndpoint = primary { return .openAICompatible }
        return primary
    }
}

/// App-wide settings for how full a conversation's context may get before
/// the session compacts it on its own. Missing entries keep the worker's
/// defaults, as requests from older clients do.
public struct AgentModelDefaults: Codable, Sendable, Equatable, Hashable {
    /// The share of the window at which automatic compaction starts; zero
    /// asks the app to try after each completed turn.
    public var automaticCompressionThreshold: Double?
    /// Whether automatic compaction runs at all; nil is on.
    public var automaticCompressionEnabled: Bool?
    /// How much recent conversation to keep verbatim after compaction, as a
    /// share of the window's tokens (0.10 through 0.80).
    public var compressionRetention: Double?

    public init(
        automaticCompressionThreshold: Double? = nil,
        automaticCompressionEnabled: Bool? = nil,
        compressionRetention: Double? = nil,
    ) {
        self.automaticCompressionThreshold = automaticCompressionThreshold
        self.automaticCompressionEnabled = automaticCompressionEnabled
        self.compressionRetention = compressionRetention
    }
}

public enum AgentReasoningEffort: String, Codable, Sendable, CaseIterable {
    case off, minimal, low, medium, high, xhigh, max
}

public enum AgentServiceTier: String, Codable, Sendable, CaseIterable { case priority, ultrafast }

public struct AgentOpenRequest: OperationRequest {
    public var modelGroup: AgentModelGroup?
    public typealias Response = AgentOpenResponse
    public static let operation = AppOperation.agentOpen
    /// Resolve credentials only when invoking an actual workflow stage.
    public var workflowOnly: Bool?
    public var projectID: String?
    public var projectName: String?
    public var temporaryID: String?
    public var sessionID: String?
    public var provider: AgentProvider?
    public var model: String?
    /// Settings ▸ Preferences ▸ Context Management, as the app has them:
    /// how full the context may get before Apelin compacts it on its own.
    public var modelDefaults: AgentModelDefaults?
    public var approvalMode: ApprovalMode
    public var asksBeforeScreen: Bool?
    public var reasoningEffort: AgentReasoningEffort?
    public var serviceTier: AgentServiceTier?
    public var modelLimits: AgentModelLimits?
    /// The reader's standing instructions, from Settings ▸ Agent ▸ Prompt
    /// Injection: the text the system prompt carries before anything else.
    /// The app sends it; a conversation an agent opens has its opener's. An
    /// open of a session that is already running answers with its task and
    /// reaches no worker, so a chat opened before the setting changed hears it
    /// through every prompt instead (`AgentPromptRequest.promptInjection`).
    public var promptInjection: String?
    public var prompt: String?
    public var closeWhenFinished: Bool?
    public var title: String?
    public var hostRestarted: Bool?
    /// What opened the conversation besides the app or an agent: `ChatChannel.weChat` or `ChatChannel.qq`.
    public var origin: String?
    /// A phone cannot unlock the screen; the setting stays the app's.
    public var allowsUnlock: Bool?

    public init(
        projectID: String? = nil, projectName: String? = nil, temporaryID: String? = nil,
        sessionID: String? = nil, provider: AgentProvider? = nil, model: String? = nil,
        modelDefaults: AgentModelDefaults? = nil,
        approvalMode: ApprovalMode = .confirm, asksBeforeScreen: Bool? = nil,
        reasoningEffort: AgentReasoningEffort? = nil, serviceTier: AgentServiceTier? = nil,
        modelLimits: AgentModelLimits? = nil, prompt: String? = nil, closeWhenFinished: Bool? = nil,
        title: String? = nil, hostRestarted: Bool? = nil, origin: String? = nil, allowsUnlock: Bool? = nil,
        promptInjection: String? = nil,
    ) {
        self.projectID = projectID; self.projectName = projectName; self.temporaryID = temporaryID
        self.sessionID = sessionID; self.provider = provider; self.model = model
        self.modelDefaults = modelDefaults
        self.approvalMode = approvalMode; self.asksBeforeScreen = asksBeforeScreen
        self.reasoningEffort = reasoningEffort; self.serviceTier = serviceTier; self.modelLimits = modelLimits
        self.prompt = prompt; self.closeWhenFinished = closeWhenFinished; self.title = title; self.hostRestarted = hostRestarted
        self.origin = origin; self.allowsUnlock = allowsUnlock; self.promptInjection = promptInjection
    }
}

public struct AgentOpenResponse: Codable, Sendable, Equatable {
    public var sessionID: String
    public var task: TaskHandle
    public init(sessionID: String, task: TaskHandle) {
        self.sessionID = sessionID; self.task = task
    }
}

/// Ties a video the user attached to the frames taken from it, which travel as attachments of their own (issue #121).
public struct AgentVideoPart: Codable, Sendable, Hashable {
    public static let maximumFrames = 8
    public static let maximumFrameBytes = 32 << 20
    /// Shared by the video file and its frames within one message.
    public var id: String
    public var name: String
    public var duration: Double?
    /// Where this frame sits in the video, in seconds; nil for the video file itself.
    public var time: Double?

    public init(id: String, name: String, duration: Double? = nil, time: Double? = nil) {
        self.id = id; self.name = name; self.duration = duration; self.time = time
    }

    /// Leaves frames out across the whole video instead of cutting off one end.
    public static func evenly<Item>(_ items: [Item], keeping count: Int) -> [Item] {
        guard count > 0 else { return [] }
        guard items.count > count else { return items }
        return (0 ..< count).map { items[(2 * $0 + 1) * items.count / (2 * count)] }
    }
}

public struct AgentInputAttachment: Codable, Sendable, Equatable {
    public var descriptor: DescriptorSlot
    public var name: String
    public var mimeType: String
    public var video: AgentVideoPart?
    public init(descriptor: DescriptorSlot, name: String, mimeType: String, video: AgentVideoPart? = nil) {
        self.descriptor = descriptor; self.name = name; self.mimeType = mimeType; self.video = video
    }
}

public struct AgentAttachment: Codable, Sendable, Hashable {
    /// Tool results never inherit the user's upload preference.
    public static let maximumToolBytes = 32 << 20

    public var path: String
    public var name: String
    public var mimeType: String
    public var video: AgentVideoPart?
    public init(path: String, name: String, mimeType: String, video: AgentVideoPart? = nil) {
        self.path = path; self.name = name; self.mimeType = mimeType; self.video = video
    }
}

public enum WorkflowAction: String, Codable, Sendable, CaseIterable {
    case start, approve, revise, repair, accept, retry, cancel, status, supplement
}

public struct WorkflowStatus: Codable, Sendable {
    public let phase: String
    public let revision: UUID
    public let choices: WorkflowRequest
    public let checkpoint: String?
    public let issues: [String]

    public init(phase: String, revision: UUID, choices: WorkflowRequest, checkpoint: String?, issues: [String]) {
        self.phase = phase; self.revision = revision; self.choices = choices
        self.checkpoint = checkpoint; self.issues = issues
    }
}

public struct WorkflowModel: Codable, Sendable, Hashable {
    public var provider: AgentProvider
    public var model: String
    public init(provider: AgentProvider, model: String) {
        self.provider = provider; self.model = model
    }
}

/// A snapshot travels with the turn so edits cannot change a running request.
public struct AgentModelGroup: Codable, Hashable, Sendable, Identifiable {
    public typealias Member = WorkflowModel
    public enum Strategy: String, Codable, Hashable, Sendable { case fallback, roundRobin }
    public enum FallbackPolicy: String, Codable, Hashable, Sendable { case `default`, always }

    public var id: String
    public var name: String
    public var members: [Member]
    public var strategy: Strategy
    public var fallbackPolicy: FallbackPolicy

    public init(
        id: String = UUID().uuidString, name: String, members: [Member],
        strategy: Strategy = .fallback, fallbackPolicy: FallbackPolicy = .default,
    ) {
        self.id = id; self.name = name; self.members = members
        self.strategy = strategy; self.fallbackPolicy = fallbackPolicy
    }
}

public struct WorkflowRequest: Codable, Sendable, Equatable {
    public var action: WorkflowAction
    public var revision: UUID?
    public var changeModels: Bool?
    /// Optional instructions the user attaches when approving a plan.
    public var approvalNotes: String?
    public var design, implementation, review: WorkflowModel
    public init(action: WorkflowAction, design: WorkflowModel, implementation: WorkflowModel, review: WorkflowModel) {
        self.action = action; self.design = design; self.implementation = implementation; self.review = review
    }
}

public struct AgentPromptRequest: OperationRequest {
    public var modelGroup: AgentModelGroup?
    public var workflow: WorkflowRequest?
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentPrompt
    public var sessionID: String
    public var text: String
    public var messageID: UUID?
    public var provider: AgentProvider?
    public var model: String?
    /// Settings ▸ Preferences ▸ Context Management, as the app has them now.
    public var modelDefaults: AgentModelDefaults?
    public var reasoningEffort: AgentReasoningEffort?
    public var serviceTier: AgentServiceTier?
    public var modelLimits: AgentModelLimits?
    public var attachments: [AgentInputAttachment]?
    public var approvalMode: ApprovalMode?
    public var asksBeforeScreen: Bool?
    public var fromSessionID: String?
    /// Which chat channel sent the message: `ChatChannel.weChat` or `ChatChannel.qq`.
    public var source: String?
    /// A phone cannot unlock the screen; the setting stays the app's.
    public var allowsUnlock: Bool?
    /// What this run may do, as the composer's mode pill sets it. Absent in
    /// older requests, which run as build.
    public var runMode: AgentRunMode?
    /// The reader's standing instructions (Settings ▸ Agent ▸ Prompt
    /// Injection), as the app has them now, carried by every prompt so a
    /// conversation that is already open hears the switch too: the text while
    /// it is on, "" while it is off or nothing is written, which withdraws
    /// instructions that session opened with. nil leaves the session's as it
    /// is, as a nil `approvalMode` does; an agent's prompt carries none.
    public var promptInjection: String?

    public init(
        sessionID: String, text: String, messageID: UUID? = nil, attachments: [AgentInputAttachment]? = nil,
        provider: AgentProvider? = nil, model: String? = nil, modelDefaults: AgentModelDefaults? = nil,
        reasoningEffort: AgentReasoningEffort? = nil,
        serviceTier: AgentServiceTier? = nil, modelLimits: AgentModelLimits? = nil, approvalMode: ApprovalMode? = nil,
        asksBeforeScreen: Bool? = nil, fromSessionID: String? = nil, source: String? = nil, allowsUnlock: Bool? = nil,
        runMode: AgentRunMode? = nil, workflow: WorkflowRequest? = nil,
        promptInjection: String? = nil, attachmentLimitMB: Int? = nil,
    ) {
        self.workflow = workflow
        self.sessionID = sessionID; self.text = text; self.messageID = messageID; self.provider = provider
        self.model = model; self.modelDefaults = modelDefaults; self.reasoningEffort = reasoningEffort; self.serviceTier = serviceTier
        self.modelLimits = modelLimits; self.attachments = attachments; self.approvalMode = approvalMode
        self.asksBeforeScreen = asksBeforeScreen; self.fromSessionID = fromSessionID
        self.source = source; self.allowsUnlock = allowsUnlock; self.runMode = runMode
        self.promptInjection = promptInjection
        self.attachmentLimitMB = attachmentLimitMB
    }

    /// Absent on older clients and channels that do not override the default.
    public var attachmentLimitMB: Int?
    public static let defaultAttachmentMB = 32
    public static let attachmentRangeMB = 1 ... 300
    public static let maximumUploadBytes = attachmentRangeMB.upperBound << 20
    /// Allow one full-size upload without multiplying the memory budget by the file count.
    /// Generated video frames have separate slots.
    public static let maximumMessageFileBytes = maximumUploadBytes

    /// Attachments one message carries, counting a video and its frames once.
    public static let maximumAttachments = 8

    /// How many attachments the user sees, given the `video` of every file sent.
    public static func attachmentCount(_ videos: [AgentVideoPart?]) -> Int {
        videos.count(where: { $0 == nil }) + Set(videos.compactMap { $0?.id }).count
    }

    public static func acceptsFileSizes(_ sizes: [Int], limitMB: Int) -> Bool {
        guard attachmentRangeMB.contains(limitMB), sizes.count <= maximumAttachments else { return false }
        var remaining = maximumMessageFileBytes
        for size in sizes {
            guard size >= 0, size <= min(limitMB << 20, remaining) else { return false }
            remaining -= size
        }
        return true
    }

    public var isWithinAttachmentLimits: Bool {
        guard Self.attachmentRangeMB.contains(attachmentLimitMB ?? Self.defaultAttachmentMB) else { return false }
        let videos = (attachments ?? []).map(\.video)
        guard videos.count <= WorkerChannel.maximumDescriptors, Self.attachmentCount(videos) <= Self.maximumAttachments else { return false }
        return Dictionary(grouping: videos.compactMap(\.self), by: \.id).values.allSatisfy { parts in
            let files = parts.count(where: { $0.time == nil })
            return files <= 1 && parts.count - files <= AgentVideoPart.maximumFrames
        }
    }
}

public struct AgentSteerRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentSteer
    public var sessionID: String
    public var text: String
    public init(sessionID: String, text: String) {
        self.sessionID = sessionID; self.text = text
    }
}

/// A waiting message's files are already owned by the session. Editing replaces text only.
public struct AgentQueueItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    public var attachments: [AgentAttachment]
    public var editing: Bool
    public var source: String?

    public init(id: UUID, text: String, attachments: [AgentAttachment] = [], editing: Bool = false, source: String? = nil) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.editing = editing
        self.source = source
    }
}

public struct AgentQueueSnapshot: Codable, Hashable, Sendable {
    public var messages: [AgentQueueItem]
    public var paused: Bool

    public init(messages: [AgentQueueItem] = [], paused: Bool = false) {
        self.messages = messages
        self.paused = paused
    }
}

public struct AgentQueueRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentQueue
    public enum Action: String, Codable, Hashable, Sendable {
        case steer, edit, delete, reorder, hold, resume
    }

    public var sessionID: String
    public var action: Action
    public var messageID: UUID?
    public var text: String?
    public var order: [UUID]?

    public init(sessionID: String, action: Action, messageID: UUID? = nil, text: String? = nil, order: [UUID]? = nil) {
        self.sessionID = sessionID
        self.action = action
        self.messageID = messageID
        self.text = text
        self.order = order
    }
}

public struct AgentWithdrawRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentWithdraw
    public var sessionID: String
    public var messageID: UUID
    public init(sessionID: String, messageID: UUID) {
        self.sessionID = sessionID
        self.messageID = messageID
    }
}

public struct AgentAbortRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentAbort
    public var sessionID: String
    public init(sessionID: String) {
        self.sessionID = sessionID
    }
}

public struct AgentCompactRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentCompact
    public var sessionID: String
    /// Settings ▸ Preferences ▸ Context Management, as the app has them:
    /// how much recent conversation a compaction keeps verbatim.
    public var modelDefaults: AgentModelDefaults?
    public init(sessionID: String, modelDefaults: AgentModelDefaults? = nil) {
        self.sessionID = sessionID
        self.modelDefaults = modelDefaults
    }
}

public struct AgentCompactionResult: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable { case compacted, tooShort, cancelled, failed }

    public var outcome: Outcome
    public var messagesCompacted: Int?
    public var message: String?
    public var summary: String?

    public init(outcome: Outcome, messagesCompacted: Int? = nil, message: String? = nil, summary: String? = nil) {
        self.outcome = outcome; self.messagesCompacted = messagesCompacted; self.message = message; self.summary = summary
    }
}

public struct AgentApproveRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentApprove
    public var sessionID: String
    public var approvalID: String
    public var decision: ApprovalDecision
    public var scope: ApprovalScope?
    public var ownerVerified: Bool?
    /// The reader's answer, with `approve`, to a request whose `detail.question` asked one (`AgentQuestion`).
    public var answer: AgentQuestionAnswer?
    /// What the reader added to their answer, when the card offered a field for it.
    public var note: String?

    public init(sessionID: String, approvalID: String, decision: ApprovalDecision, scope: ApprovalScope? = nil, ownerVerified: Bool? = nil, answer: AgentQuestionAnswer? = nil, note: String? = nil) {
        self.sessionID = sessionID; self.approvalID = approvalID; self.decision = decision; self.scope = scope; self.ownerVerified = ownerVerified
        self.answer = answer; self.note = note
    }
}

/// The model the next message will use, applied to an already-open session.
public struct AgentConfigureRequest: OperationRequest {
    public var modelGroup: AgentModelGroup?
    public typealias Response = AgentConfigureResponse
    public static let operation = AppOperation.agentConfigure
    public var sessionID: String
    public var provider: AgentProvider
    public var model: String
    public var reasoningEffort: AgentReasoningEffort?
    public var serviceTier: AgentServiceTier?
    public var modelLimits: AgentModelLimits?

    public init(
        sessionID: String, provider: AgentProvider, model: String,
        reasoningEffort: AgentReasoningEffort? = nil, serviceTier: AgentServiceTier? = nil,
        modelLimits: AgentModelLimits? = nil,
    ) {
        self.sessionID = sessionID; self.provider = provider; self.model = model
        self.reasoningEffort = reasoningEffort; self.serviceTier = serviceTier; self.modelLimits = modelLimits
    }
}

public struct AgentConfigureResponse: Codable, Sendable, Equatable {
    /// False when a run was going: nothing changed, and the choice is the next prompt's to take.
    public var applied: Bool
    public var tokens: Int?
    public var window: Int?

    public init(applied: Bool, tokens: Int? = nil, window: Int? = nil) {
        self.applied = applied; self.tokens = tokens; self.window = window
    }
}

public struct AgentUpdatePolicyRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentUpdatePolicy
    public var sessionID: String
    public var approvalMode: ApprovalMode?
    public var asksBeforeScreen: Bool?

    public init(sessionID: String, approvalMode: ApprovalMode? = nil, asksBeforeScreen: Bool? = nil) {
        self.sessionID = sessionID; self.approvalMode = approvalMode; self.asksBeforeScreen = asksBeforeScreen
    }
}

public enum AgentAttachTag: TaskOperationTag { public static let operation = AppOperation.agentAttach }
public typealias AgentAttachRequest = TaskAttach<AgentAttachTag>

public struct AgentListRequest: OperationRequest {
    public typealias Response = AgentListResponse
    public static let operation = AppOperation.agentList
    public var projectID: String?
    public var projectName: String?
    public init(projectID: String? = nil, projectName: String? = nil) {
        self.projectID = projectID; self.projectName = projectName
    }
}

public struct AgentListResponse: Codable, Sendable, Equatable {
    public var sessions: [AgentSessionSummary]
    public var unreachedProjects: Int?
    public init(sessions: [AgentSessionSummary] = [], unreachedProjects: Int? = nil) {
        self.sessions = sessions; self.unreachedProjects = unreachedProjects
    }
}

public struct AgentCloseRequest: OperationRequest {
    public typealias Response = Acknowledged
    public static let operation = AppOperation.agentClose
    public var sessionID: String
    public init(sessionID: String) {
        self.sessionID = sessionID
    }
}

public enum AgentSkillSource: String, Codable, Sendable { case builtIn, user }

public struct AgentSkill: Codable, Sendable, Equatable {
    public var name: String
    public var description: String
    public var source: AgentSkillSource
    public var body: String
    public var files: [String]
    public var location: String?
    public var isEnabled: Bool?

    public var isEnabledForChats: Bool {
        isEnabled != false
    }

    public init(
        name: String, description: String, source: AgentSkillSource, body: String,
        files: [String] = [], location: String? = nil, isEnabled: Bool? = nil,
    ) {
        self.name = name; self.description = description; self.source = source; self.body = body
        self.files = files; self.location = location; self.isEnabled = isEnabled
    }
}

public struct AgentSkillProblem: Codable, Sendable, Equatable {
    public var location: String?
    public var message: String
    public init(location: String?, message: String) {
        self.location = location; self.message = message
    }
}

public struct AgentSkillListRequest: OperationRequest {
    public typealias Response = AgentSkillListResponse
    public static let operation = AppOperation.agentSkillList
    public var includeBodies: Bool?
    public var name: String?
    public init(includeBodies: Bool? = nil, name: String? = nil) {
        self.includeBodies = includeBodies; self.name = name
    }
}

public struct AgentSkillListResponse: Codable, Sendable, Equatable {
    public var skills: [AgentSkill]
    public var problems: [AgentSkillProblem]
    public init(skills: [AgentSkill] = [], problems: [AgentSkillProblem] = []) {
        self.skills = skills; self.problems = problems
    }
}

public extension ApelinError.Reason {
    static let offline = Self(rawValue: "offline")
    static let network = Self(rawValue: "network")
    static let timeout = Self(rawValue: "timeout")
    static let authentication = Self(rawValue: "authentication")
    static let quota = Self(rawValue: "quota")
    static let rateLimit = Self(rawValue: "rateLimit")
    static let server = Self(rawValue: "server")
    static let contextOverflow = Self(rawValue: "contextOverflow")
    static let unstopped = Self(rawValue: "unstopped")
}

public enum AgentNoticeRules {
    public static let eventKind = "notice"
    public static let maximumTitleLength = 40
    public static let maximumBodyLength = 180
    public static let maximumPerTurn = 3
    public static let minimumInterval: TimeInterval = 30

    private static let bidirectionalControls: Set<UInt32> = [
        0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
    ]

    public static func plain(_ text: String?) -> String? {
        guard let text else { return nil }
        var line = String.UnicodeScalarView()
        var space = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                space = !line.isEmpty; continue
            }
            if scalar.properties.generalCategory == .control || bidirectionalControls.contains(scalar.value) {
                continue
            }
            if space {
                line.append(" "); space = false
            }
            line.append(scalar)
        }
        return line.isEmpty ? nil : String(line)
    }

    public static func bounded(_ text: String?, limit: Int) -> String? {
        guard let line = plain(text) else { return nil }
        guard line.count > limit else { return line }
        var cut = String(line.prefix(limit - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) < 30 {
            cut = String(cut[..<space])
        }
        let trailing = CharacterSet.whitespaces.union(.punctuationCharacters)
        while let last = cut.unicodeScalars.last, trailing.contains(last) {
            cut.unicodeScalars.removeLast()
        }
        return cut + "…"
    }
}

public enum ScreenConsent {
    public static let detailKey = "screenControl"
    public static let programs = ["icli", "uiopen", "uishoot"]

    public static func asks(_ setting: Bool?) -> Bool {
        setting != false
    }

    /// Let the Agent Unlock the Device (owner, 2026-11-27): the app's second
    /// switch, shown in Permission Mode only while Ask Before Using the
    /// Screen is off. It lets an agent press unlock on the Lock Screen with
    /// the passcode the user saved and tested in Apelin, so work that needs
    /// the screen can carry on while the device is locked. Absent is off, so
    /// a caller that never heard of it cannot unlock, and a device with no
    /// passcode needs none to be unlocked.
    public static func allowsUnlock(_ setting: Bool?) -> Bool {
        setting == true
    }

    /// Whether a session may press unlock: either switch lets it, since the
    /// screen switch asks for that use of the screen on a card, which names
    /// the unlock, before any approval mode runs it.
    public static func mayUnlock(asksBeforeScreen: Bool, allowsUnlock: Bool) -> Bool {
        asksBeforeScreen || allowsUnlock
    }

    public static func usesScreen(_ spec: RunCodeSpec) -> Bool {
        switch spec {
        case let .argv(argv): program(inArgv: argv) != nil
        case let .script(interpreter, source): program(inArgv: [interpreter, source]) != nil
        }
    }

    public static func program(inArgv argv: [String]) -> String? {
        argv.lazy.compactMap { program(in: $0) }.first
    }

    public static func program(in text: String) -> String? {
        let bytes = Array(text.lowercased().utf8)
        return programs.first { contains(Array($0.utf8), asWordIn: bytes) }
    }

    private static func contains(_ word: [UInt8], asWordIn bytes: [UInt8]) -> Bool {
        guard bytes.count >= word.count else { return false }
        for start in 0 ... bytes.count - word.count where bytes[start ..< start + word.count].elementsEqual(word) {
            let end = start + word.count
            if start == 0 || !isNameByte(bytes[start - 1]), end == bytes.count || !isNameByte(bytes[end]) {
                return true
            }
        }
        return false
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (0x61 ... 0x7A).contains(byte) || (0x30 ... 0x39).contains(byte) || byte == 0x5F
    }
}

public enum TokenEstimate {
    public static func tokens(in text: some StringProtocol) -> Double {
        var ascii = 0, other = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                ascii += 1
            } else {
                other += 1
            }
        }
        return Double(ascii) / 4 + Double(other)
    }
}

public enum ErrorDescription {
    public static func localized(_ text: String) -> String {
        let domainPrefix = "Error Domain="
        guard text.hasPrefix(domainPrefix),
              let code = text.range(of: " Code="),
              let open = text.range(of: " \"", range: code.upperBound ..< text.endIndex),
              let number = Int(text[code.upperBound ..< open.lowerBound])
        else { return text }
        let rest = text[open.upperBound...]
        guard let close = rest.range(of: "\" UserInfo={")?.lowerBound ?? (rest.hasSuffix("\"") ? rest.index(before: rest.endIndex) : nil) else { return text }
        let sentence = rest[..<close]
        guard sentence.isEmpty || sentence == "(null)" else { return String(sentence) }
        let domain = String(text[text.index(text.startIndex, offsetBy: domainPrefix.count) ..< code.lowerBound])
        return NSError(domain: domain, code: number).localizedDescription
    }
}

public extension ApelinService {
    func agentOpen(_ request: AgentOpenRequest = AgentOpenRequest()) async throws -> AgentOpenResponse {
        try await send(request)
    }

    func agentQueue(_ request: AgentQueueRequest) async throws {
        _ = try await send(request)
    }

    func agentWithdraw(sessionID: String, messageID: UUID) async throws {
        _ = try await send(AgentWithdrawRequest(sessionID: sessionID, messageID: messageID))
    }

    func agentAbort(sessionID: String) async throws {
        _ = try await send(AgentAbortRequest(sessionID: sessionID))
    }

    func agentCompact(sessionID: String, modelDefaults: AgentModelDefaults? = nil) async throws {
        _ = try await send(AgentCompactRequest(sessionID: sessionID, modelDefaults: modelDefaults))
    }

    func agentApprove(sessionID: String, approvalID: String, decision: ApprovalDecision, scope: ApprovalScope? = nil, ownerVerified: Bool? = nil, answer: AgentQuestionAnswer? = nil, note: String? = nil) async throws {
        _ = try await send(AgentApproveRequest(sessionID: sessionID, approvalID: approvalID, decision: decision, scope: scope, ownerVerified: ownerVerified, answer: answer, note: note))
    }

    func agentConfigure(_ request: AgentConfigureRequest) async throws -> AgentConfigureResponse {
        try await send(request)
    }

    func agentUpdatePolicy(sessionID: String, approvalMode: ApprovalMode? = nil, asksBeforeScreen: Bool? = nil) async throws {
        _ = try await send(AgentUpdatePolicyRequest(sessionID: sessionID, approvalMode: approvalMode, asksBeforeScreen: asksBeforeScreen))
    }

    func agentAttach(_ request: AgentAttachRequest) async throws -> TaskEventBatch {
        try await send(request)
    }

    func agentList(projectID: String? = nil, projectName: String? = nil) async throws -> AgentListResponse {
        try await send(AgentListRequest(projectID: projectID, projectName: projectName))
    }

    func agentClose(sessionID: String) async throws {
        _ = try await send(AgentCloseRequest(sessionID: sessionID))
    }

    func agentRewritePrompt(_ request: AgentRewritePromptRequest) async throws -> AgentRewritePromptResponse {
        try await send(request)
    }

    func agentSkillList(includeBodies: Bool? = nil, name: String? = nil) async throws -> AgentSkillListResponse {
        try await send(AgentSkillListRequest(includeBodies: includeBodies, name: name))
    }
}
