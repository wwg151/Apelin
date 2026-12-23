import Foundation

/// What a run is allowed to do, as the composer's pill sets it.
///
/// Plan runs may read and search only; build runs do everything the approval
/// mode allows; automatic runs are build runs that ask nothing.
public enum AgentRunMode: String, Sendable, Hashable, Codable, CaseIterable {
    case plan
    case build
    case auto

    /// The order the pill cycles in.
    public static let cycle: [AgentRunMode] = [.build, .plan, .auto]

    public var next: AgentRunMode {
        switch self {
        case .build: .plan
        case .plan: .auto
        case .auto: .build
        }
    }

    /// What the agent is told before a message that goes out in this mode.
    public var instruction: String? {
        switch self {
        case .build, .auto:
            nil
        case .plan:
            """
            Read what you need — the files, the log, the read-only commands of shell_run's \
            presets (ls, cat, head, tail, wc, file, stat, plutil -p, and git status, git diff, \
            git log) — write the steps with apelin_todo_write, and answer with what you would \
            change and why. Do not edit, create or delete a file, and do not build, install or \
            run anything that changes the device.
            """
        }
    }

    /// The approval mode a run starts in, for a mode that sets one. Automatic
    /// runs ask nothing; the other two keep whatever the reader chose.
    public var impliedApprovalMode: ApprovalMode? {
        switch self {
        case .auto: .full
        case .plan, .build: nil
        }
    }
}
