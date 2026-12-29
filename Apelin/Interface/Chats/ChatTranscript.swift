import ApelinCore
import ApelinProtocol
import CryptoKit
import Foundation

/// Folds ordered host events into visible rows with deterministic IDs.
/// Incremental `append` matches rebuilding from all events at the same `now`.
struct ChatTranscript {
    var messages: [ChatMessage] = []
    var isWorking = false
    var isCompacting = false
    /// How full the conversation's context is, from the last `contextUsage`
    /// event the host recorded; outlives the run.
    var contextUsage: ChatContextUsage?
    var isActive: Bool {
        isWorking || isCompacting
    }

    // OutputTally estimates streamed text, reasoning and tool arguments. Never
    // use the display clock or mix a previous request's samples into this one.
    private static let rateWindow: TimeInterval = 2
    // A tool boundary ends the sample series, not the turn. Keep the last
    // measurement until its original expiry, never extending it for tool I/O.
    private static let streamBoundaries: Set<String> = ["messageStarted", "replyUsage", "message", "toolCall", "toolResult"]
    private static let resetsRate = endsAttempt.subtracting(streamBoundaries).union([
        "messageDiscarded", "reconnecting", "waitingForNetwork",
    ])
    private var measuredRate: (tokensPerSecond: Double, expires: Date)?

    func outputRate(at now: Date) -> (tokensPerSecond: Double, expires: Date)? {
        guard isWorking, let measuredRate, now < measuredRate.expires else { return nil }
        return measuredRate
    }

    var approvalIDs: [UUID: String] = [:]
    private(set) var quietDeadline: Date?
    private(set) var eventCount = 0
    static let quietInterval: TimeInterval = 1.5

    private var rows: [ChatMessage] = []
    private var firstRows: [UUID: Int] = [:]
    private(set) var pendingQueue = AgentQueueSnapshot()
    // Display only: pending messages are not part of the delivered history.
    private var queuedRows: [ChatMessage] = []

    static func queueSnapshot(_ event: TaskEvent) -> AgentQueueSnapshot? {
        // persisted-read: project the queue without rewriting the original event
        guard event.kind == "pendingQueue", let snapshot = try? event.payload?.decode(AgentQueueSnapshot.self),
              Set(snapshot.messages.map(\.id)).count == snapshot.messages.count else { return nil }
        return snapshot
    }

    // A snapshot acknowledges each draft separately, including its own file paths.
    static func receipts(_ event: TaskEvent) -> [AgentQueueItem] {
        if let snapshot = queueSnapshot(event) { return snapshot.messages }
        guard let id = userMessageID(of: event) else { return [] }
        return [.init(id: id, text: event.payload?["text"]?.stringValue ?? "",
                      attachments: attachments(in: event.payload?["attachments"]))]
    }

    private mutating func pauseQueue() {
        guard !pendingQueue.messages.isEmpty else { return }
        pendingQueue.paused = true
        for i in pendingQueue.messages.indices { pendingQueue.messages[i].editing = false }
    }

    private var lastEventTime: Date?
    private var thinking: (index: Int, started: Date)?
    private var assistant: Int?
    private var toolRows: [String: Int] = [:]
    private var callReasons: [String: String] = [:]
    private var unanswered: UUID?
    private var receivedTokens: Int?
    private var rateSamples: [(time: Date, tokens: Int)] = []

    private mutating func resetRate() {
        rateSamples.removeAll(keepingCapacity: true)
        measuredRate = nil
    }

    private mutating func sampleOutput(_ total: Int, after previousTotal: Int, from event: TaskEvent) {
        guard event.payload?["historical"]?.boolValue != true else {
            resetRate()
            return
        }
        let tokens: Int
        if let sample = event.payload?["sampleTokens"] {
            guard let value = sample.doubleValue, let count = Int(exactly: value), count >= 0 else { return }
            tokens = count
        } else {
            tokens = total
        }
        // TaskEvent.time is encoded to whole seconds. Keep the worker's
        // fractional timestamp even when several samples arrive in one batch.
        let time: Date
        if let stamp = event.payload?["sampledAt"] {
            guard let seconds = stamp.doubleValue, seconds.isFinite,
                  seconds < event.time.timeIntervalSince1970 + 1 else { return }
            time = Date(timeIntervalSince1970: seconds)
        } else {
            // Legacy workers: use the first count in each whole second.
            time = event.time
            if let last = rateSamples.last, time == last.time, tokens >= last.tokens,
               time.timeIntervalSince1970.rounded() == time.timeIntervalSince1970 { return }
        }
        if let last = rateSamples.last {
            // Billing can repeat the final streamed sample. It is not a new delta.
            if time == last.time, tokens == last.tokens { return }
            if time <= last.time || time.timeIntervalSince(last.time) >= Self.rateWindow || tokens < last.tokens {
                resetRate()
            }
        }
        while let first = rateSamples.first, time.timeIntervalSince(first.time) > Self.rateWindow {
            rateSamples.removeFirst()
        }
        // Normally at most nine events (one every 250 ms); bound malformed replays too.
        if rateSamples.count == 16 { rateSamples.removeFirst() }
        rateSamples.append((time, tokens))
        guard let first = rateSamples.first else { return }
        // A short reply or tool call may fit in a single host sample. Estimate
        // that burst over one 250 ms reporting interval until we can measure it
        // against a second timestamp. Never use a billing-only correction here.
        if rateSamples.count == 1, event.payload?["sampleTokens"] != nil,
           tokens > previousTotal, outputRate(at: time) == nil {
            measuredRate = (Double(tokens - previousTotal) / 0.25, time.addingTimeInterval(Self.rateWindow))
        }
        let elapsed = time.timeIntervalSince(first.time)
        guard elapsed >= 0.2, tokens > first.tokens else { return }
        measuredRate = (Double(tokens - first.tokens) / elapsed, time.addingTimeInterval(Self.rateWindow))
    }
    private var turnStart: Date?
    private var turnUsage: ChatMessage.TurnUsage?

    // `assistant` tracks only the streaming segment. Tools clear it, and a
    // discarded attempt can remove rows. Choose from surviving replies at the end.
    private var turnRowStart = 0

    private mutating func stampReply(at date: Date) {
        guard let reply = rows[turnRowStart...].lastIndex(where: {
            $0.role == .assistant && $0.failure == nil && (!$0.text.isEmpty || !$0.attachments.isEmpty)
        }) else { return }
        rows[reply].turnUsage = turnUsage
        if let turnStart, date >= turnStart {
            rows[reply].turnSeconds = Int(date.timeIntervalSince(turnStart))
        }
        // Keep the controls beside the totals even when a file follows the text.
        let target = rows[turnRowStart...reply].last {
            $0.role == .assistant && $0.failure == nil && !$0.text.isEmpty
        }
        rows[reply].replyActionID = target?.id
    }
    /// Streaming attempt range so `messageDiscarded` rolls back partial rows without duplicating replies.
    private var attempt: (rows: Int, unanswered: UUID?)?
    private var recovery: ChatMessage.Recovery?

    private static let endsAttempt: Set<String> = [
        "prompt", "steer", "message", "toolCall", "toolResult", "approvalRequested", "approvalResolved",
        "error", "finished", "compactionStarted", "compactionFinished", TaskEvent.stateKind,
    ]
    private static let endsRecovery = endsAttempt.union(["messageStarted", "thinking", "toolCallPreparing", "text"])

    init() {}

    init(
        events: [TaskEvent], sending: [ComposerDraft] = [], conversationTitle: (String) -> String? = { _ in nil },
        now: Date? = nil, attachment: (AgentAttachment) -> ComposerAttachment?,
    ) {
        append(events, sending: sending, conversationTitle: conversationTitle, now: now, attachment: attachment)
    }

    mutating func append(
        _ events: some Collection<TaskEvent>, sending: [ComposerDraft] = [], conversationTitle: (String) -> String? = { _ in nil },
        now: Date? = nil, stoppedWithoutEnd: Bool = false,
        toolAttachment: ((AgentAttachment) -> ComposerAttachment?)? = nil, attachment: (AgentAttachment) -> ComposerAttachment?,
    ) {
        let previousQueue = pendingQueue.messages
        // Key by event position because reopened sessions restart seq numbering (`ChatRecord.reopen`).
        for (index, event) in zip(eventCount..., events) {
            let payload = event.payload
            let text = payload?["text"]?.stringValue ?? ""
            let id = Self.rowID("event:\(index)")
            // Queue changes do not count as reply activity or reset the quiet timer.
            if event.kind == "pendingQueue" {
                if var snapshot = Self.queueSnapshot(event) {
                    snapshot.messages.removeAll { firstRows[$0.id] != nil }
                    snapshot.paused = snapshot.paused && !snapshot.messages.isEmpty
                    pendingQueue = snapshot
                }
                continue
            }
            // Session progress isn't reply activity. Preserve rollback, recovery and quiet time.
            if event.kind == TaskEvent.stateKind && !Self.endsTask(event) { continue }
            let previousEventTime = lastEventTime
            lastEventTime = event.time
            if Self.endsAttempt.contains(event.kind) { attempt = nil }
            if Self.resetsRate.contains(event.kind) || payload?["historical"]?.boolValue == true {
                resetRate()
            } else if Self.streamBoundaries.contains(event.kind) {
                rateSamples.removeAll(keepingCapacity: true)
            }
            recovery = Self.endsRecovery.contains(event.kind) ? nil : recovery
            switch event.kind {
            case "prompt", "steer":
                finishThinking(at: event.time)
                assistant = nil
                let messageID = Self.userMessageID(of: event) ?? id
                pendingQueue.messages.removeAll { $0.id == messageID }
                if pendingQueue.messages.isEmpty { pendingQueue.paused = false }
                if firstRows[messageID] == nil {
                    var message = Self.userMessage(id: messageID, text: text, payload: payload, attachment: attachment)
                    message.continuesTurn = event.kind == "steer" && turnStart != nil
                    if !message.continuesTurn {
                        // Replayed prompts can be adjacent without a finished event.
                        endTurn(at: previousEventTime ?? event.time)
                        turnStart = event.time
                    }
                    message.sentAt = event.time
                    message.sender = Self.sourceLine(payload?["source"]?.stringValue)
                        ?? payload?["from"]?.stringValue.map { Self.senderLine(conversationTitle($0)) }
                    add(message)
                }
                (unanswered, isWorking) = (messageID, true)
            case "queued":
                guard let messageID = Self.userMessageID(of: event), firstRows[messageID] == nil,
                      !pendingQueue.messages.contains(where: { $0.id == messageID }) else { break }
                pendingQueue.messages.append(.init(id: messageID, text: text,
                    attachments: Self.attachments(in: payload?["attachments"]), source: payload?["source"]?.stringValue))
            case "queueDropped":
                let ids = Self.identifiers(in: payload?["ids"])
                pendingQueue.messages.removeAll { ids.contains($0.id) }
                if pendingQueue.messages.isEmpty { pendingQueue.paused = false }
            case "messageStarted":
                assistant = nil
                finishThinking(at: event.time)
                attempt = (rows.count, unanswered)
                startThinking(id: id, at: event.time)
                isWorking = true
            case "messageDiscarded":
                guard let attempt else { break }
                rows.removeSubrange(attempt.rows...)
                firstRows = firstRows.filter { $0.value < attempt.rows }
                (thinking, assistant, unanswered, self.attempt) = (nil, nil, attempt.unanswered, nil)
            case "reconnecting", "waitingForNetwork":
                recovery = event.kind == "reconnecting" ? .reconnecting : .waitingForNetwork
            case "thinking", "toolCallPreparing":
                // Activity events are authoritative that the turn is still alive. This
                // matters when a runtime update cleared the summary between a tool
                // result and the next reasoning chunk.
                isWorking = true
                if thinking == nil {
                    startThinking(id: id, at: event.time)
                }
                if event.kind == "thinking", let thinking {
                    rows[thinking.index].text += text
                }
            case "text", "message":
                isWorking = true
                finishThinking(at: event.time)
                guard !text.isEmpty else { break }
                unanswered = nil
                if assistant == nil {
                    assistant = rows.count
                    add(ChatMessage(id: id, role: .assistant, text: ""))
                }
                rows[assistant!].text = event.kind == "message" ? text : rows[assistant!].text + text
            case "toolCall":
                isWorking = true
                if thinking == nil, Self.standInAnchor(after: rows, unanswered: unanswered) != nil {
                    startThinking(id: id, at: event.time)
                }
                finishThinking(at: event.time)
                (assistant, unanswered) = (nil, nil)
                guard let toolID = payload?["id"]?.stringValue else { break }
                toolRows[toolID] = rows.count
                let (name, arguments) = (payload?["tool"]?.stringValue ?? "", payload?["arguments"]?.stringValue)
                let parsed = Self.decodeJSON(arguments)
                var row = ChatMessage(id: id, role: .tool, text: Self.toolTitle(name, values: parsed))
                row.tool = name
                (row.detail, row.awaitsResult, row.banner) = (arguments ?? "", true, ToolCallBanner(tool: name, arguments: arguments, title: row.text))
                if let reason = parsed?["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                    callReasons[toolID] = reason
                }
                add(row)
            case "toolResult":
                // A tool result belongs to the still-open turn. Keep the activity
                // row alive even if an interleaved runtime snapshot cleared it.
                isWorking = true
                if let toolID = payload?["id"]?.stringValue, let index = toolRows[toolID] {
                    let output = payload?["output"]?.stringValue ?? ""
                    rows[index].detail += "\n\n" + output
                    rows[index].awaitsResult = false
                    if rows[index].banner?.file != nil, payload?["isError"]?.boolValue != true {
                        rows[index].banner?.change = ToolCallBanner.lineChange(in: output)
                    }
                }
                let files = Self.attachments(in: payload?["attachments"])
                guard !files.isEmpty else { break }
                let shown = ComposerAttachment.merging(files) { item in
                    if let toolAttachment { return toolAttachment(item) }
                    return attachment(item)
                }
                add(ChatMessage(id: id, role: .assistant, text: "", attachments: shown))
                unanswered = id
            case "approvalRequested":
                guard let approvalID = payload?["approvalID"]?.stringValue else { break }
                let rowID = Self.rowID(approvalID)
                approvalIDs[rowID] = approvalID
                let title = ApprovalCardText.title(payload)
                    ?? Self.toolTitle(payload?["tool"]?.stringValue ?? "", values: Self.decodeJSON(payload?["arguments"]?.stringValue))
                let callReason = payload?["toolCallID"]?.stringValue.flatMap { callReasons[$0] }
                var request = ChatMessage(id: rowID, role: .approval(nil), text: title + "\n\n" + ApprovalCardText.detail(payload, title: title, callReason: callReason))
                if payload?["tool"]?.stringValue == AgentToolName.questionAsk.rawValue,
                   let question = try? payload?["detail"]?[AgentQuestionRules.detailKey]?.decode(AgentQuestion.self) {
                    request.question = question
                    request.tool = AgentToolName.questionAsk.rawValue
                    request.text = question.question + "\n\n" + question.options.map(\.label).joined(separator: "\n")
                }
                request.runsAsRoot = ApprovalCardText.isRoot(payload)
                request.isScreenControl = payload?["detail"]?[ScreenConsent.detailKey] != nil
                request.approvalSections = request.question != nil ? [] : ApprovalCardText.sections(payload, title: title, callReason: callReason)
                add(request)
            case "approvalResolved":
                guard let approvalID = payload?["approvalID"]?.stringValue, let index = firstRows[Self.rowID(approvalID)] else { break }
                rows[index].role = .approval(payload?["decision"]?.stringValue == "approve" ? .approve : .deny)
            case "error":
                let message = payload?["message"]?.stringValue.map(ErrorDescription.localized) ?? ""
                var row = ChatMessage(id: id, role: .assistant, text: message)
                row.failure = ChatFailure(message: message, reason: payload?["reason"]?.stringValue.map(ApelinError.Reason.init(rawValue:)))
                add(row)
            case "replyUsage":
                func count(_ key: String) -> Int {
                    guard let value = payload?[key]?.doubleValue, let n = Int(exactly: value), n >= 0, n <= Int.max / 8 else { return 0 }
                    return n
                }
                var total = turnUsage ?? ChatMessage.TurnUsage()
                let read = count("read")
                let input = count("input") + read + count("write")
                let output = count("output")
                guard total.input <= Int.max - input, total.output <= Int.max - output else { break }
                total.input += input
                total.output += output
                total.read += read
                turnUsage = total
            case "received":
                if let value = payload?["tokens"]?.doubleValue, let tokens = Int(exactly: value), tokens >= 0 {
                    sampleOutput(tokens, after: receivedTokens ?? 0, from: event)
                    receivedTokens = tokens
                }
            case "contextUsage":
                // Outlives the run it was recorded in: it describes the
                // conversation, and only a compaction brings it down.
                if let usage = ChatContextUsage(payload) {
                    contextUsage = usage
                }
            case TaskEvent.stateKind, "finished":
                if event.kind == TaskEvent.stateKind {
                    isCompacting = false
                    pauseQueue()
                }
                endTurn(at: event.time)
            case "compactionStarted":
                isCompacting = true
            case "compactionFinished":
                isCompacting = false
                guard payload?["outcome"]?.stringValue == AgentCompactionResult.Outcome.compacted.rawValue else { break }
                assistant = nil
                add(ChatMessage(id: id, role: .compaction, text: payload?["summary"]?.stringValue ?? ""))
                unanswered = isWorking ? id : unanswered
            default: break
            }
        }
        eventCount += events.count
        if stoppedWithoutEnd { pauseQueue() }
        if stoppedWithoutEnd, isActive {
            isCompacting = false
            attempt = nil
            recovery = nil
            endTurn(at: lastEventTime ?? now ?? Date())
        }
        // Resolve only the final snapshot, never historical queues or every streamed token.
        if previousQueue != pendingQueue.messages {
            queuedRows = pendingQueue.messages.map { item in
                var row = ChatMessage(id: item.id, role: .user, text: item.text,
                                      attachments: ComposerAttachment.merging(item.attachments, read: attachment))
                row.isQueued = true
                row.sender = Self.sourceLine(item.source)
                return row
            }
        }
        show(sending: sending, now: now)
    }

    private mutating func endTurn(at date: Date) {
        finishThinking(at: date)
        stampReply(at: date)
        turnRowStart = rows.count
        turnStart = nil
        turnUsage = nil
        assistant = nil
        resetRate()
        (isWorking, receivedTokens) = (false, nil)
    }

    private mutating func show(sending: [ComposerDraft], now: Date?) {
        messages = Self.presentationRows(rows)
        quietDeadline = nil
        if isWorking {
            if let unanswered, messages.last?.id == unanswered {
                messages.append(Self.standIn(after: unanswered))
            } else if let reply = Self.standInAnchor(after: messages, unanswered: unanswered), let last = lastEventTime {
                let deadline = last.addingTimeInterval(Self.quietInterval)
                if let now, now >= deadline {
                    messages.append(Self.standIn(after: reply))
                } else {
                    quietDeadline = deadline
                }
            }
            Self.keepTrailingSummaryRunning(&messages, receivedTokens: receivedTokens, recovery: recovery)
        }
        // Acknowledged drafts get their bubble from queuedRows in turnRows instead.
        var startsTurn = !isWorking && pendingQueue.messages.isEmpty
        let waiting = Set(pendingQueue.messages.map(\.id))
        for draft in sending where !waiting.contains(draft.id) && !messages.contains(where: { $0.id == draft.id }) {
            var message = ChatMessage(id: draft.id, role: .user, text: draft.text, attachments: draft.attachments)
            message.isQueued = !startsTurn
            messages.append(message)
            if startsTurn {
                messages.append(Self.standIn(after: draft.id))
                startsTurn = false
            }
        }
    }

    private mutating func add(_ row: ChatMessage) {
        firstRows[row.id] = firstRows[row.id] ?? rows.count
        rows.append(row)
    }

    private static func userMessage(
        id: UUID, text: String, payload: JSONValue?, attachment: (AgentAttachment) -> ComposerAttachment?,
    ) -> ChatMessage {
        ChatMessage(id: id, role: .user, text: text, attachments: ComposerAttachment.merging(attachments(in: payload?["attachments"]), read: attachment))
    }

    /// Reads an attachment array strictly (all valid or empty), avoiding JSON round-trip decoding.
    static func attachments(in value: JSONValue?) -> [AgentAttachment] {
        guard case let .array(items)? = value else { return [] }
        let files = items.compactMap { item -> AgentAttachment? in
            guard let path = item["path"]?.stringValue, let name = item["name"]?.stringValue,
                  let mimeType = item["mimeType"]?.stringValue else { return nil }
            guard let video = item["video"], video != .null else { return AgentAttachment(path: path, name: name, mimeType: mimeType) }
            return (try? video.decode(AgentVideoPart.self)).map { AgentAttachment(path: path, name: name, mimeType: mimeType, video: $0) }
        }
        return files.count == items.count ? files : []
    }

    static func identifiers(in value: JSONValue?) -> Set<UUID> {
        guard case let .array(items)? = value else { return [] }
        let ids = items.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) }
        return ids.count == items.count ? Set(ids) : []
    }

    static func userMessageID(of event: TaskEvent) -> UUID? {
        guard ["prompt", "steer", "queued"].contains(event.kind) else { return nil }
        return event.payload?["id"]?.stringValue.flatMap(UUID.init(uuidString:))
    }

    static func endsTask(_ event: TaskEvent) -> Bool {
        event.kind == TaskEvent.stateKind
            && event.payload?["state"]?.stringValue.flatMap(TaskState.init(rawValue:))?.isTerminal == true
    }

    private static func keepTrailingSummaryRunning(_ rows: inout [ChatMessage], receivedTokens: Int?, recovery: ChatMessage.Recovery?) {
        guard let index = rows.lastIndex(where: { !$0.role.needsApproval }) else { return }
        guard case let .thinking(_, tools) = rows[index].role else {
            guard receivedTokens != nil, rows[index].role == .assistant,
                  let summary = rows[..<index].lastIndex(where: { $0.role != .assistant }),
                  case .thinking = rows[summary].role else { return }
            (rows[summary].receivedTokens, rows[summary].receivedSettles) = (receivedTokens, true)
            return
        }
        rows[index].role = .thinking(seconds: nil, tools: tools)
        rows[index].runningTools = rows[index].trace.count(where: \.awaitsResult)
        rows[index].receivedTokens = receivedTokens
        rows[index].banner = rows[index].trace.last { $0.role == .tool }?.banner
        rows[index].recovery = recovery
    }

    private static func standIn(after row: UUID) -> ChatMessage {
        ChatMessage(id: rowID("answer:\(row)"), role: .thinking(seconds: nil, tools: 0), text: "")
    }

    /// Folds thoughts, tool calls and approvals between replies into one summary row.
    static func presentationRows(_ messages: [ChatMessage]) -> [ChatMessage] {
        var combined: [ChatMessage] = []
        var summary: Int?
        for (index, message) in messages.enumerated() {
            switch message.role {
            case let .thinking(seconds, _):
                let isEmpty = seconds != nil && message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if let summary, case let .thinking(previousSeconds, tools) = combined[summary].role {
                    combined[summary].role = .thinking(seconds: previousSeconds.flatMap { e in seconds.map { e + $0 } }, tools: tools)
                    guard !isEmpty else { break }
                    combined[summary].text = [combined[summary].text, message.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    combined[summary].trace.append(message)
                } else {
                    guard !isEmpty || (messages.indices.contains(index + 1) && (messages[index + 1].role == .tool || messages[index + 1].role.isApproval)) else { break }
                    summary = combined.count
                    var header = message
                    (header.role, header.trace) = (.thinking(seconds: seconds, tools: 0), isEmpty ? [] : [message])
                    combined.append(header)
                }
            case .tool, .approval:
                let index = summary ?? {
                    combined.append(ChatMessage(id: Self.rowID("trace:\(message.id)"), role: .thinking(seconds: 0, tools: 0), text: ""))
                    return combined.count - 1
                }()
                summary = index
                combined[index].trace.append(message)
                if case let .thinking(seconds, _) = combined[index].role {
                    combined[index].role = .thinking(seconds: seconds, tools: combined[index].trace.count(where: { $0.role == .tool }))
                }
                if message.role.needsApproval {
                    combined.append(message)
                }
            case .user, .assistant, .compaction:
                summary = nil
                combined.append(message)
            }
        }
        return combined.filter {
            guard case let .thinking(seconds?, tools) = $0.role else { return true }
            return seconds > 0 || tools > 0
        }
    }

    private static func standInAnchor(after rows: [ChatMessage], unanswered: UUID?) -> UUID? {
        guard let last = rows.last, last.id == unanswered || last.role == .assistant else { return nil }
        return last.id
    }

    private mutating func startThinking(id: UUID, at date: Date) {
        let anchor = Self.standInAnchor(after: rows, unanswered: unanswered) ?? unanswered
        (thinking, unanswered) = ((rows.count, date), nil)
        add(anchor.map(Self.standIn(after:)) ?? ChatMessage(id: id, role: .thinking(seconds: nil, tools: 0), text: ""))
    }

    private mutating func finishThinking(at date: Date) {
        guard let thinking else { return }
        rows[thinking.index].role = .thinking(seconds: max(0, Int(date.timeIntervalSince(thinking.started))), tools: 0)
        self.thinking = nil
    }

    static func senderLine(_ title: String?) -> String {
        guard let title, !title.isEmpty else { return String(localized: "From another chat") }
        return String(localized: "From \(title)")
    }

    /// A message a chat channel sent is marked with that channel's own name
    /// over its bubble; a source this build does not know names nothing.
    static func sourceLine(_ source: String?) -> String? {
        guard let source else { return nil }
        switch source {
        case ChatChannel.weChat: return senderLine(String(localized: "WeChat"))
        case ChatChannel.qq: return senderLine(String(localized: "QQ ClawBot"))
        default: return nil
        }
    }

    private static func decodeJSON(_ raw: String?) -> JSONValue? {
        raw.flatMap { try? JSONCoding.decode(JSONValue.self, from: Data($0.utf8)) }
    }

    private static func toolTitle(_ name: String, values: JSONValue?) -> String {
        guard let tool = AgentToolName.canonical(name) else {
            return name.replacingOccurrences(of: "_", with: " ").capitalized
        }
        let path = values?["path"]?.stringValue ?? ""
        switch tool {
        case .fileRead: return path.isEmpty ? String(localized: "Read a file") : String(localized: "Read \(path)")
        case .fileWrite, .fileCreate: return path.isEmpty ? String(localized: "Write a file") : String(localized: "Write \(path)")
        case .fileEdit: return path.isEmpty ? String(localized: "Edit a file") : String(localized: "Edit \(path)")
        case .fileList: return String(localized: "List files")
        case .fileGrep, .fileFind: return String(localized: "Search files")
        case .fileShow:
            guard case let .array(items)? = values?["paths"] else { return String(localized: "Show a file") }
            let paths = items.compactMap(\.stringValue)
            return paths.count > 1 ? String(localized: "Show \(paths.count) files") : (paths.first.map { String(localized: "Show \($0)") } ?? String(localized: "Show a file"))
        case .fileExtract: return String(localized: "Unpack an archive")
        case .shellRun: return String(localized: "Run a command")
        case .sdkAnalyzeFramework, .sdkReadHeader: return String(localized: "Read the SDK")
        case .projectBuild: return String(localized: "Build the project")
        case .packageInstall: return String(localized: "Install the package")
        case .packageRemove: return String(localized: "Remove the package")
        case .packageList: return String(localized: "List installed packages")
        case .packagePublish: return String(localized: "Publish to the package repository")
        case .packageRelease: return String(localized: "Publish a GitHub release")
        case .packageConfirmLoaded: return String(localized: "Check the tweak loaded")
        case .screenCapture: return String(localized: "Capture the screen")
        case .screenReadTree: return String(localized: "Inspect the screen")
        case .screenInteract: return String(localized: "Interact with the screen")
        case .logRead: return String(localized: "Read logs")
        case .crashList, .crashRead: return String(localized: "Read crash reports")
        case .crashSymbolicate: return String(localized: "Symbolicate a crash")
        case .deviceRespring: return String(localized: "Restart SpringBoard")
        case .memoryList: return String(localized: "Read memories")
        case .memorySave: return String(localized: "Save a memory")
        case .memoryDelete: return String(localized: "Delete a memory")
        case .skillList: return String(localized: "List skills")
        case .skillRead: return String(localized: "Read a skill")
        case .skillSave: return String(localized: "Save a skill")
        case .skillRemove: return String(localized: "Remove a skill")
        case .projectCheckDistribution: return String(localized: "Check for distribution")
        case .gitStatus: return String(localized: "Check the repository")
        case .gitDiff: return String(localized: "Read the changes")
        case .gitStage: return String(localized: "Stage changes")
        case .gitUnstage: return String(localized: "Unstage changes")
        case .gitCommit: return String(localized: "Commit changes")
        case .gitInit: return String(localized: "Create repository")
        case .gitFetch: return String(localized: "Fetch from the remote")
        case .gitPull: return String(localized: "Pull from the remote")
        case .gitPush: return String(localized: "Push to the remote")
        case .gitClone: return String(localized: "Import the repository")
        case .gitSquash: return String(localized: "Squash commits")
        case .gitRemoteList: return String(localized: "List the remotes")
        case .gitRemoteSet: return String(localized: "Set a remote")
        case .gitRemoteRemove: return String(localized: "Remove a remote")
        case .gitResetToRemote: return String(localized: "Reset to the remote")
        case .gitReadSettings: return String(localized: "Read the Git settings")
        case .gitSetAuthor: return String(localized: "Set the commit author")
        case .gitSaveCredential: return String(localized: "Save a Git credential")
        case .gitRemoveCredential: return String(localized: "Remove a Git credential")
        case .gitCreateRepository: return String(localized: "Create a GitHub repository")
        case .gitForkRepository: return String(localized: "Fork a GitHub repository")
        case .gitCreateIssue: return String(localized: "Create a GitHub issue")
        case .gitCommentIssue: return String(localized: "Comment on a GitHub issue")
        case .gitListWorkflows: return String(localized: "List GitHub workflows")
        case .gitRunWorkflow: return String(localized: "Run a GitHub workflow")
        case .gitListWorkflowRuns: return String(localized: "List workflow runs")
        case .conversationCreate: return String(localized: "Create a chat")
        case .conversationSend: return String(localized: "Send to a chat")
        case .conversationList: return String(localized: "List chats")
        case .conversationRead: return String(localized: "Read a chat")
        case .conversationStop: return String(localized: "Stop a chat")
        case .conversationCompact: return String(localized: "Compact the context")
        case .modelList: return String(localized: "List models")
        case .todoList: return String(localized: "Read the todo list")
        case .todoWrite: return String(localized: "Update the todo list")
        case .questionAsk: return String(localized: "Ask a question")
        case .notificationSend: return String(localized: "Send a notification")
        case .webFetch:
            let host = values?["url"]?.stringValue.flatMap { URLComponents(string: $0)?.host } ?? ""
            return host.isEmpty ? String(localized: "Read a webpage") : String(localized: "Read \(host)")
        case .feedbackSend: return String(localized: "Send feedback")
        case .feedbackRead: return String(localized: "Read a feedback issue")
        case .feedbackEdit: return String(localized: "Edit a feedback issue")
        case .toolchainList: return String(localized: "List toolchains")
        case .sdkList: return String(localized: "List SDKs")
        case .toolchainSetup: return String(localized: "Set up a toolchain")
        case .sdkImport: return String(localized: "Import an SDK")
        case .toolchainSelfTest: return String(localized: "Test the toolchain")
        case .projectSetEnvironment: return String(localized: "Switch the toolchain or SDK")
        case .templateList: return String(localized: "List project templates")
        case .projectList: return String(localized: "List projects")
        case .projectRename: return String(localized: "Rename the project")
        case .projectDelete: return String(localized: "Delete a project")
        case .projectCreate:
            let project = values?["name"]?.stringValue ?? ""
            return project.isEmpty ? String(localized: "Create a project") : String(localized: "Create \(project)")
        }
    }

    /// Project separately so the event fold, queue and reply statistics keep
    /// their original rows. A draft and its echo share the same disclosure.
    var turnRows: [ChatMessage] {
        let active = isWorking || messages.last(where: { !$0.isQueued })?.role.isThinking == true
        var grouped = Self.groupTurns(messages, running: active, tokens: receivedTokens, settles: assistant != nil)
        // Host order precedes local sends still awaiting a receipt. Neither starts a turn.
        if !queuedRows.isEmpty {
            let insertion = grouped.firstIndex(where: \.isQueued) ?? grouped.endIndex
            grouped.insert(contentsOf: queuedRows, at: insertion)
        }
        return grouped
    }

    static func groupTurns(_ items: [ChatMessage], running: Bool, tokens: Int?, settles: Bool) -> [ChatMessage] {
        let last = items.lastIndex(where: \.startsTurn)
        var result: [ChatMessage] = []
        var index = 0
        while index < items.count {
            let user = items[index]
            result.append(user)
            index += 1
            guard user.startsTurn else { continue }
            let live = running && index - 1 == last
            let end = items[index...].firstIndex { $0.startsTurn || $0.isQueued } ?? items.endIndex
            let members = items[index..<end]
            if live || members.contains(where: { $0.role.isActivity }) {
                var header = ChatMessage(id: rowID("turn:\(user.id)"), role: .thinking(seconds: live ? nil : 0, tools: 0), text: "")
                header.turnMessageID = user.id
                header.turnRunning = live
                if live {
                    let legacy = tokens == nil ? members.last(where: { $0.receivedTokens != nil }) : nil
                    header.receivedTokens = tokens ?? legacy?.receivedTokens
                    header.receivedSettles = legacy?.receivedSettles ?? settles
                }
                result.append(header)
            }
            for var member in members {
                if member.role.isActivity {
                    member.turnMessageID = user.id
                    member.receivedTokens = nil
                    member.receivedSettles = false
                }
                result.append(member)
            }
            index = end
        }
        return result
    }

    static func processID(_ turn: UUID) -> UUID { rowID("process:\(turn)") }

    private static func rowID(_ value: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

/// How full a conversation's context is: what the agent measures for
/// compaction (`contextUsage`), read against the model's window.
struct ChatContextUsage: Equatable {
    /// What the conversation takes now.
    var tokens: Int
    /// What it may take before compaction.
    var window: Int

    init(tokens: Int, window: Int) {
        self.tokens = max(0, tokens)
        self.window = max(0, window)
    }

    /// From an event's payload, and only with a window to read it against.
    init?(_ payload: JSONValue?) {
        guard let tokens = payload?["tokens"]?.doubleValue,
              let window = payload?["window"]?.doubleValue,
              window > 0
        else { return nil }
        self.init(tokens: Int(tokens), window: Int(window))
    }

    /// How much of the window is used, 0 ... 1.
    var fraction: Double {
        guard window > 0 else { return 0 }
        return min(1, max(0, Double(tokens) / Double(window)))
    }

    /// The figure the ring writes, in the user's locale: "12%".
    var percentText: String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// What VoiceOver reads for the ring: the share and the room.
    var spoken: String {
        String(localized: "\(percentText) of \(window.formatted()) tokens used")
    }
}
