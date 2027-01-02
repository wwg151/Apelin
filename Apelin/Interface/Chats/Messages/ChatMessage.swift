import ApelinProtocol
import Foundation

/// A conversation row or an ordered entry in its summary's trace.
struct ChatMessage: Identifiable, Hashable {
    enum Role: Hashable {
        case user, assistant, tool, compaction
        case thinking(seconds: Int?, tools: Int)
        case approval(ApprovalDecision?)

        var isActivity: Bool {
            switch self {
            case .thinking, .tool: true
            default: false
            }
        }

        var isApproval: Bool {
            switch self {
            case .approval: true
            default: false
            }
        }

        var needsApproval: Bool {
            self == .approval(nil)
        }

        var isThinking: Bool {
            switch self {
            case .thinking(nil, _): true
            default: false
            }
        }
    }

    enum Recovery: Hashable {
        case waitingForNetwork, reconnecting
    }

    var id: UUID
    var role: Role
    var text: String
    /// A tool row's call, by the name the model used (`AgentToolName`): which
    /// tool it is, for the symbol its line and its trace row are drawn with.
    var tool: String?
    var detail = ""
    var trace: [ChatMessage] = []
    var attachments: [ComposerAttachment]
    var isQueued = false
    var continuesTurn = false
    var startsTurn: Bool { role == .user && !isQueued && !continuesTurn }
    var sender: String?
    var banner: ToolCallBanner?
    var awaitsResult = false
    var runningTools = 0
    var recovery: Recovery?
    var failure: ChatFailure?
    var sentAt: Date?
    var turnSeconds: Int?
    var turnUsage: TurnUsage?
    var replyActionID: UUID?
    var hasReplyFooter: Bool { replyActionID != nil || turnUsage != nil || turnSeconds != nil }

    struct TurnUsage: Hashable {
        var input = 0
        var output = 0
        var read = 0

        var hitRate: Double? {
            input > 0 ? Double(read) / Double(input) : nil
        }
    }

    // Presentation only. A header has a stable ID independent of its segments.
    var turnMessageID: UUID?
    var turnRunning: Bool?
    var isTurnHeader: Bool { turnRunning != nil }
    var foldsProcessSteps = false
    var activityJoinsPrevious = false
    var receivedTokens: Int?
    var receivedSettles = false
    var runsAsRoot = false
    var isScreenControl = false
    var question: AgentQuestion?
    /// Local workflow approval card only: offers the optional notes field.
    var allowsApprovalNotes = false
    /// Local workflow card only. Its message ID is the report revision.
    struct Review: Hashable {
        let chatID: UUID
        let issues: [String]
    }

    var review: Review?
    var approvalSections: [ApprovalCardText.Section] = []

    var activityTitle: String {
        guard case let .thinking(seconds, tools) = role else { return text }
        guard let seconds else {
            return switch recovery {
            case .waitingForNetwork: String(localized: "Waiting for Network…")
            case .reconnecting: String(localized: "Reconnecting…")
            case nil:
                runningTools <= 0 ? String(localized: "Thinking…")
                    : runningTools == 1 ? String(localized: "Executing tool…")
                    : String(localized: "Executing \(runningTools) tools…")
            }
        }
        return Self.workTitle(seconds: max(0, seconds), tools: max(0, tools))
    }

    /// What a stretch of a run did, in words: "Thought for 3 seconds and
    /// called 2 tools", and every shorter form of it. A step's own line says
    /// how long it thought; a summary's line says what the whole run did.
    static func workTitle(seconds: Int, tools: Int) -> String {
        if seconds <= 0 {
            guard tools > 0 else { return "" }
            return tools == 1 ? String(localized: "Called 1 tool") : String(localized: "Called \(tools) tools")
        }
        if tools <= 0 {
            return seconds == 1
                ? String(localized: "Thought for 1 second")
                : String(localized: "Thought for \(seconds) seconds")
        }
        if seconds == 1 {
            return tools == 1
                ? String(localized: "Thought for 1 second and called 1 tool")
                : String(localized: "Thought for 1 second and called \(tools) tools")
        }
        return tools == 1
            ? String(localized: "Thought for \(seconds) seconds and called 1 tool")
            : String(localized: "Thought for \(seconds) seconds and called \(tools) tools")
    }

    var approvalTitle: String {
        text.components(separatedBy: "\n\n").first ?? ""
    }

    var approvalDetail: String {
        text.components(separatedBy: "\n\n").dropFirst().joined(separator: "\n\n")
    }

    init(id: UUID = UUID(), role: Role, text: String, attachments: [ComposerAttachment] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.attachments = attachments
    }
}

/// The identity and content a step draws, compared instead of the whole
/// message: its attachments and nested trace stay out of it, so an unchanged
/// step keeps what is on screen while a stream grows the last one in place.
struct ChatMessageShape: Hashable {
    let id: UUID
    let role: ChatMessage.Role
    let text: String
    let detail: String
    let tool: String?
    let banner: ToolCallBanner?
    let awaitsResult: Bool

    init(_ message: ChatMessage) {
        id = message.id
        role = message.role
        text = message.text
        detail = message.detail
        tool = message.tool
        banner = message.banner
        awaitsResult = message.awaitsResult
    }
}

/// The height measured for each step a row draws, by step.
///
/// A row asks for its height on every layout pass, and a step is expensive to
/// measure: one opened call, or a thought still being written, lays text out.
/// `Stamp` is everything the height depends on — the shape, whether the step
/// is open, the width, the text size — and a step whose stamp is unchanged
/// answers from here without being laid out again. Fitting a whole stack of
/// steps to answer for one of them is what made opening a call cost its run.
struct ChatStepHeights<Stamp: Equatable> {
    private struct Entry {
        var stamp: Stamp
        var height: CGFloat
    }

    /// Past this many the cache starts again: it holds the steps of the runs
    /// being read, and their text with them.
    private let capacity: Int
    private var entries: [UUID: Entry] = [:]

    init(capacity: Int = 1024) {
        self.capacity = capacity
    }

    var count: Int { entries.count }

    /// The height `id` was measured at in `stamp`, measuring it now when the
    /// stamp a step is in is not the one it was measured in.
    mutating func height(for id: UUID, stamp: Stamp, measure: () -> CGFloat) -> CGFloat {
        if let entry = entries[id], entry.stamp == stamp { return entry.height }
        let height = measure()
        if entries.count >= capacity, entries[id] == nil {
            entries.removeAll(keepingCapacity: true)
        }
        entries[id] = Entry(stamp: stamp, height: height)
        return height
    }

    /// Steps are identified by ids that are never reused, so a step that is
    /// gone costs its entry only until the cap clears them.
    mutating func forget() {
        entries.removeAll(keepingCapacity: true)
    }
}
