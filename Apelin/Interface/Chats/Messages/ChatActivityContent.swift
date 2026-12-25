import Foundation

/// Semantic visibility shared by the projection, the row and its measurement.
/// A summary's steps are its trace's, empty thought placeholders are not
/// steps, and the line under a running summary is its newest activity.
enum ChatActivityContent {
    /// What the line says now.
    enum Line: Equatable {
        /// A call, and which one: `token` tells two calls worded the same
        /// apart, so the line redraws for the second.
        case call(ToolCallBanner, token: Int)
        /// A thought still being written, as much of it as the line shows.
        case thought(String)
    }
    /// What the summary says on the line above its steps: while it runs, what
    /// the run is doing and what it waits on; once finished, what it thought
    /// and called in words.
    static func title(_ message: ChatMessage) -> String {
        message.foldsProcessSteps ? "" : message.activityTitle
    }

    /// The banner drawn under the title, while the run is still going.
    static func banner(_ message: ChatMessage) -> ToolCallBanner? {
        message.foldsProcessSteps || message.role.isThinking ? message.banner : nil
    }

    /// The steps this summary's trace shows under its line.
    static func steps(_ message: ChatMessage) -> [ChatMessage] {
        guard !message.foldsProcessSteps else { return [] }
        return TraceStep.messages(of: message).filter { step in
            if case .thinking = step.role {
                return step.text.contains(where: { !$0.isWhitespace })
            }
            return true
        }
    }

    /// A summary's newest words while a thought is still being written, drawn
    /// under its title: a line that rolls as more arrives (`ChatRollingLine`).
    /// A reader watching a run wants to see what it is thinking without
    /// opening anything.
    static func preview(_ message: ChatMessage) -> String? {
        guard message.role.isThinking else { return nil }
        let text = message.text
        return text.contains(where: { !$0.isWhitespace }) ? text : nil
    }

    /// The line under a summary now: the newest step of its trace — a thought
    /// still being written, or the call it is on, whichever came last. Both
    /// are drawn by `ToolCallBannerView`, each with its own symbol.
    static func line(_ message: ChatMessage) -> Line? {
        // A finished trace keeps its last call for disclosure, not a live preview.
        guard message.role.isThinking || message.foldsProcessSteps else { return nil }
        let steps = message.trace
        if let newest = steps.last {
            if let text = preview(newest) {
                return .thought(text)
            }
            if newest.role == .tool, let call = newest.banner {
                return .call(call, token: callToken(of: steps))
            }
        }
        // No step to go by (an older transcript): the summary's own.
        if let text = preview(message) {
            return .thought(text)
        }
        return banner(message).map { .call($0, token: callToken(of: steps)) }
    }

    /// How many calls the run has made: a model repeating the same words for
    /// the next call still gets its line redrawn.
    private static func callToken(of steps: [ChatMessage]) -> Int {
        steps.count(where: { $0.role == .tool })
    }

    static func hasContent(_ message: ChatMessage) -> Bool {
        !title(message).isEmpty || line(message) != nil
            || (!message.foldsProcessSteps && message.receivedTokens != nil)
            || !steps(message).isEmpty
    }
}
