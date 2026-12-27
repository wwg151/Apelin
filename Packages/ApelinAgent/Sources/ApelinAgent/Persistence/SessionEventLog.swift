import struct ApelinProtocol.AgentModelGroup
import struct ApelinProtocol.AgentQueueRequest
import struct ApelinProtocol.AgentQueueSnapshot
import struct ApelinProtocol.ApelinError
import struct ApelinProtocol.WorkflowRequest
import enum ApelinProtocol.AgentProvider
import Foundation
import KWWKAI

enum SessionStoreError: Error, Equatable, LocalizedError {
    case invalidSessionID(String)
    case corrupt(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case let .invalidSessionID(id): "'\(id)' is not a session id"
        case let .corrupt(detail): "session record is damaged: \(detail)"
        case let .io(detail): detail
        }
    }
}

struct SessionMetadata: Sendable, Hashable, Codable {
    var id: String
    var project: ProjectIdentity
    var provider: ProviderConfiguration
    var agentProvider: AgentProvider?
    var modelID: String?
    var mode: ApprovalMode
    var created: Date
    /// What opened the conversation besides the app or an agent: `wechat` or `qq`.
    var origin: String?
    var modelGroup: AgentModelGroup?
}

/// Persists `sessions/<id>/` (`session.json`, `events.jsonl`, `transcript.json`).
/// Coalesces streamed text/thinking deltas up to `recordBytes` or `recordDeadline` while writing every
/// other event immediately; `attach(afterSeq:)` replays historical records off-actor before going live.
actor SessionEventLog {
    let directory: URL
    let opened: Summary
    private let events: URL
    private var nextSeq: UInt64
    private var length: UInt64
    private var handle: FileHandle?
    private var pending: PendingDelta?
    private var deadline: Task<Void, Never>?
    private var subscribers: [UUID: Subscriber] = [:]
    private(set) var decodes: Int

    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()

    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    static let recordBytes = 512
    static let recordDeadline: Duration = .milliseconds(250)
    static let replayChunkBytes = 1 << 20

    private static let newline = UInt8(ascii: "\n")
    private static let quote = UInt8(ascii: "\"")
    private static let dateKey = Array(#"{"date":""#.utf8)
    private static let eventKey = Array(#"","event":{""#.utf8)

    struct Summary: Sendable, Equatable {
        var lastSeq: UInt64 = 0
        var userMessageIDs: Set<UUID> = []
        // Legacy queued bubbles and the new waiting list have different replay semantics.
        var pendingMessageIDs: [UUID] = []
        var pendingQueue: AgentQueueSnapshot?
        var hasTitle = false
        var openApprovals: [String] = []

        /// Event kinds decoded during the opening scan (all others are skipped by byte inspection).
        static let kinds: Set<String> = ["userMessage", "userMessageQueued", "queuedMessagesDropped", "pendingQueue", "titleUpdated", "approvalRequested", "approvalResolved"]

        init() {}
        init(_ records: [SessionEventRecord]) {
            records.forEach { add($0) }
        }

        mutating func add(_ record: SessionEventRecord) {
            lastSeq = record.seq
            switch record.event {
            case let .pendingQueue(snapshot):
                pendingQueue = snapshot
                // A full snapshot supersedes legacy echoes, including deleted
                // IDs that must never be returned as drafts on a later reopen.
                pendingMessageIDs.removeAll()
            case let .userMessageQueued(id, _, _, _): pendingMessageIDs.append(id)
            case let .queuedMessagesDropped(ids):
                let dropped = Set(ids)
                pendingMessageIDs.removeAll { dropped.contains($0) }
            case let .userMessage(id, _, _, _):
                userMessageIDs.insert(id)
                pendingMessageIDs.removeAll { $0 == id }
            case .titleUpdated: hasTitle = true
            case let .approvalRequested(request): openApprovals.append(request.id)
            case let .approvalResolved(id, _): openApprovals.removeAll { $0 == id }
            default: break
            }
        }
    }

    private struct PendingDelta {
        var thinking: Bool
        var text: String
        var date: Date
        var event: AgentSessionEvent {
            thinking ? .thinkingDelta(text) : .textDelta(text)
        }
    }

    private final class Subscriber {
        let continuation: AsyncStream<SessionEventRecord>.Continuation
        var held: [SessionEventRecord]?
        var replay: Task<Void, Never>?
        init(_ continuation: AsyncStream<SessionEventRecord>.Continuation) {
            self.continuation = continuation
        }
    }

    init(sessionsRoot: URL, sessionID: String) throws {
        guard Self.isValidSessionID(sessionID) else { throw SessionStoreError.invalidSessionID(sessionID) }
        let directory = sessionsRoot.appendingPathComponent(sessionID, isDirectory: true)
        try Self.makeDirectory(sessionsRoot)
        try Self.makeDirectory(directory)
        let events = directory.appendingPathComponent("events.jsonl")
        if !FileManager.default.fileExists(atPath: events.path) {
            guard FileManager.default.createFile(atPath: events.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw SessionStoreError.io("could not create \(events.lastPathComponent)")
            }
        }
        let scan = try Self.scan(events)
        let handle = try FileHandle(forWritingTo: events)
        if scan.length < scan.size {
            try handle.truncate(atOffset: UInt64(scan.length))
        }
        _ = try handle.seekToEnd()
        self.directory = directory
        self.events = events
        self.handle = handle
        opened = scan.summary
        current = scan.summary
        nextSeq = scan.summary.lastSeq + 1
        length = UInt64(scan.length)
        decodes = scan.decodes
    }

    static func isValidSessionID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    var lastSeq: UInt64 {
        nextSeq - 1
    }

    // The worker asks after session initialization. Repaired user messages are
    // history, but the restored queue and the following workflow status are live.
    private var supplementReplayBoundary: UInt64?

    func restoreOrdinaryQueue(_ snapshot: AgentQueueSnapshot) throws {
        try append(.pendingQueue(snapshot))
        if supplementReplayBoundary == nil { supplementReplayBoundary = lastSeq - 1 }
    }

    func replayBoundary() throws -> UInt64 {
        try flush()
        return supplementReplayBoundary ?? lastSeq
    }

    func append(_ event: AgentSessionEvent) throws {
        guard handle != nil else { return }
        switch event {
        case let .textDelta(text): try join(text, thinking: false)
        case let .thinkingDelta(text): try join(text, thinking: true)
        default: try flush(); try write(event, date: Date())
        }
    }

    /// Replays records after `afterSeq` off-actor, then switches to live delivery without gaps or duplicates.
    func attach(afterSeq: UInt64, pausing pause: (@Sendable () async -> Void)? = nil) throws -> AsyncStream<SessionEventRecord> {
        guard handle != nil else { throw SessionStoreError.io("the session's event log is closed") }
        let (stream, continuation) = AsyncStream<SessionEventRecord>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        let subscriber = Subscriber(continuation)
        subscribers[id] = subscriber
        continuation.onTermination = { [weak self] _ in Task { await self?.detach(id) } }
        if afterSeq < lastSeq {
            subscriber.held = []
            let (events, length, lastSeq) = (events, length, lastSeq)
            subscriber.replay = Task.detached {
                let decodes = await Self.replay(events, length: length, afterSeq: afterSeq, lastSeq: lastSeq, to: continuation, pausing: pause)
                await self.replayEnded(id, decodes: decodes)
            }
        }
        return stream
    }

    func records(afterSeq: UInt64) throws -> [SessionEventRecord] {
        try flush()
        let read = try Self.readRecords(events)
        decodes += read.decodes
        return read.records.filter { $0.seq > afterSeq }
    }

    func close() {
        try? dropSupplements()
        try? flush()
        for subscriber in subscribers.values {
            subscriber.replay?.cancel(); subscriber.continuation.finish()
        }
        subscribers.removeAll()
        try? handle?.close()
        handle = nil
    }

    private func detach(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.replay?.cancel()
    }

    private func replayEnded(_ id: UUID, decodes: Int) {
        self.decodes += decodes
        guard let subscriber = subscribers[id] else { return }
        for record in subscriber.held ?? [] {
            subscriber.continuation.yield(record)
        }
        subscriber.held = nil
        subscriber.replay = nil
    }

    // MARK: - Writing

    private func join(_ text: String, thinking: Bool) throws {
        if pending?.thinking == !thinking {
            try flush()
        }
        if pending == nil {
            pending = PendingDelta(thinking: thinking, text: "", date: Date())
        }
        pending?.text += text
        if (pending?.text.utf8.count ?? 0) >= Self.recordBytes {
            try flush()
        } else if deadline == nil {
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: Self.recordDeadline) } catch { return }
                await self?.deadlinePassed()
            }
        }
    }

    private func deadlinePassed() {
        guard !Task.isCancelled else { return }; try? flush()
    }

    private func flush() throws {
        deadline?.cancel()
        deadline = nil
        guard let pending else { return }
        try write(pending.event, date: pending.date)
        self.pending = nil
    }

    private func write(_ event: AgentSessionEvent, date: Date) throws {
        guard let handle else { return }
        let record = SessionEventRecord(seq: nextSeq, date: date, event: event)
        var line = try encoder.encode(record)
        line.append(Self.newline)
        do {
            try handle.write(contentsOf: line)
        } catch {
            try? handle.truncate(atOffset: length)
            throw error
        }
        length += UInt64(line.count)
        nextSeq += 1
        current.add(record)
        for subscriber in subscribers.values {
            if subscriber.held == nil {
                subscriber.continuation.yield(record)
            } else {
                subscriber.held?.append(record)
            }
        }
    }

    // MARK: - Metadata and transcript

    func writeMetadata(_ metadata: SessionMetadata) throws {
        try writeAtomically(encoder.encode(metadata), name: "session.json")
    }

    func readMetadata() throws -> SessionMetadata? {
        try readJSON("session.json")
    }

    func updateSelection(provider: ProviderConfiguration, agentProvider: AgentProvider?, modelID: String?, group: AgentModelGroup?) throws {
        guard var metadata = try readMetadata(),
              metadata.modelGroup != group || metadata.provider != provider || metadata.agentProvider != agentProvider || metadata.modelID != modelID
        else { return }
        metadata.provider = provider
        metadata.agentProvider = agentProvider
        metadata.modelID = modelID
        metadata.modelGroup = group
        try writeMetadata(metadata)
    }

    func updateMode(_ mode: ApprovalMode) throws {
        guard var metadata = try readMetadata() else { return }
        metadata.mode = mode
        try writeMetadata(metadata)
    }

    func writeTranscript(_ messages: [Message]) throws {
        try writeAtomically(encoder.encode(messages), name: "transcript.json")
    }

    // workflow.json owns both sides of a dequeue. events.jsonl is a projection:
    // after a crash, repair missing events from the checkpoint, never the reverse.
    private var current: Summary
    private var workflow: WorkflowState?
    private var supplementRequest: WorkflowRequest?
    private var editWaiter: AsyncStream<Void>.Continuation?
    var waitingForSupplementEdit: Bool { editWaiter != nil }

    private var phaseChanged: ApelinError {
        ApelinError(.conflict, "Workflow phase changed / 协作阶段已变化，请重新发送")
    }

    private static func admission(_ state: WorkflowState) -> WorkflowRequest? {
        guard state.model != nil, let revision = state.revision else { return nil }
        var request = state.choices
        request.action = .supplement
        request.revision = revision
        request.changeModels = nil
        return request
    }

    func openSupplements(for state: WorkflowState) {
        if workflow == nil { workflow = state }
        guard handle != nil, let workflow, state.phase == workflow.phase,
              let request = Self.admission(state), request == Self.admission(workflow) else {
            try? dropSupplements()
            return
        }
        supplementRequest = request
        // A retry reopens the paused list. Its checkpoint already exists and
        // subsequent mutations/recovery also reconcile the displayed snapshot.
        try? publishSupplements()
    }

    private func publishSupplements(recovering: Bool = false) throws {
        let firstRecovery = recovering && supplementReplayBoundary == nil
        guard let workflow, firstRecovery || workflow.supplementQueue != nil else { return }
        let queue = workflow.supplementQueue ?? .init()
        let snapshot = AgentQueueSnapshot(messages: queue.messages.map {
            .init(id: $0.id, text: $0.text, attachments: $0.attachments, editing: queue.editing == $0.id)
        }, paused: !queue.messages.isEmpty && supplementRequest == nil)
        guard firstRecovery || current.pendingQueue != snapshot else { return }
        // A reconnect may skip the last page of history. Publish even an
        // unchanged or empty queue once per open, only marking success on write.
        try append(.pendingQueue(snapshot))
        if firstRecovery { supplementReplayBoundary = lastSeq - 1 }
    }

    private func commitQueue(_ queue: WorkflowState.SupplementQueue, in state: WorkflowState) throws {
        var saved = state
        saved.supplementQueue = queue
        try checkpoint(saved)
        // A different item can become the head (e.g. steer) while the
        // previous head is being edited. Never consume the held item itself.
        if queue.editing == nil || queue.editing != queue.messages.first?.id { finishEditWait() }
        try publishSupplements()
    }

    func enqueueSupplement(_ item: WorkflowState.Supplement, request: WorkflowRequest, save: @Sendable () throws -> [WorkflowFile]? = { nil }) throws {
        guard handle != nil, request == supplementRequest, let workflow else { throw phaseChanged }
        var queue = workflow.supplementQueue ?? .init()
        guard !current.userMessageIDs.contains(item.id), workflow.decisions[item.id] == nil,
              workflow.supplements?.contains(where: { $0.id == item.id }) != true,
              workflow.uploads?.contains(where: { $0.id == item.id }) != true,
              !queue.deleted.contains(item.id), !queue.messages.contains(where: { $0.id == item.id }) else {
            try publishSupplements()
            return
        }
        var item = item
        if item.files == nil { item.files = try save() }
        queue.messages.append(item)
        try commitQueue(queue, in: workflow)
    }

    func manageSupplementQueue(_ request: AgentQueueRequest) throws {
        let conflict = ApelinError(.conflict, "Queue changed / 等待队列已变化，请刷新")
        guard handle != nil, request.sessionID == directory.lastPathComponent,
              let workflow, workflow.model != nil, var queue = workflow.supplementQueue else { throw conflict }
        switch request.action {
        case .reorder:
            guard let order = request.order, order.count == queue.messages.count else { throw conflict }
            var byID = Dictionary(queue.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            queue.messages = try order.map { id in
                guard let item = byID.removeValue(forKey: id) else { throw conflict }
                return item
            }
        case .resume where request.messageID == nil:
            // A queue action has neither a revision nor workflow credentials.
            // It cannot retry a failed phase or release somebody else's edit.
            guard supplementRequest != nil, queue.editing == nil else {
                throw ApelinError(.conflict, "Retry the workflow phase / 请重试当前协作阶段")
            }
            try publishSupplements()
            return
        default:
            guard let id = request.messageID, let index = queue.messages.firstIndex(where: { $0.id == id }) else { throw conflict }
            switch request.action {
            case .hold:
                guard queue.editing == nil || queue.editing == id else { throw conflict }
                queue.editing = id
            case .edit:
                guard queue.editing == id else { throw conflict }
                let item = queue.messages[index]
                guard let text = request.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !item.attachments.isEmpty else {
                    throw ApelinError(.badRequest, "Empty follow-up / 补充消息不能为空")
                }
                guard text.count <= 200_000 else {
                    throw ApelinError(.badRequest, "Follow-up cannot exceed 200,000 characters / 补充消息不能超过 200000 个字符")
                }
                queue.messages[index] = .init(id: id, text: text, files: item.files)
                queue.editing = nil
            case .resume:
                guard queue.editing == id else { throw conflict }
                queue.editing = nil
            case .delete:
                queue.messages.remove(at: index)
                queue.deleted.insert(id)
                if queue.editing == id { queue.editing = nil }
            case .steer:
                guard queue.editing != id else { throw conflict }
                let item = queue.messages.remove(at: index)
                queue.messages.insert(item, at: 0)
            case .reorder: throw conflict
            }
        }
        try commitQueue(queue, in: workflow)
    }

    private func finishEditWait() {
        editWaiter?.finish()
        editWaiter = nil
    }

    func takeSupplement(for state: WorkflowState) async throws -> WorkflowState.Supplement? {
        // nil closes the phase. An edit is NOT an empty queue: suspend this
        // boundary without blocking the actor, then recheck admission on wake.
        while true {
            try Task.checkCancellation()
            guard handle != nil, let request = supplementRequest, request == Self.admission(state),
                  let workflow, workflow.phase == state.phase, editWaiter == nil else { throw phaseChanged }
            guard var queue = workflow.supplementQueue, !queue.messages.isEmpty else {
                supplementRequest = nil
                return nil
            }
            if queue.editing == queue.messages.first?.id {
                let (stream, continuation) = AsyncStream<Void>.makeStream()
                editWaiter = continuation
                for await _ in stream {}
                if Task.isCancelled { finishEditWait(); throw CancellationError() }
                continue
            }
            let item = queue.messages.removeFirst()
            var saved = state
            saved.supplements = (workflow.supplements ?? []) + [item]
            try commitQueue(queue, in: saved)
            return item
        }
    }

    // Only the legacy withdraw command asks the client to restore a draft.
    func withdrawSupplement(_ id: UUID) throws {
        try manageSupplementQueue(.init(sessionID: directory.lastPathComponent, action: .delete, messageID: id))
        try append(.queuedMessagesDropped(ids: [id]))
    }

    // The old failure/abort entry point now pauses rather than discards.
    func dropSupplements() throws {
        guard supplementRequest != nil || editWaiter != nil else { return }
        supplementRequest = nil
        finishEditWait()
        try publishSupplements()
    }

    func recoverSupplements(_ state: WorkflowState) throws -> Set<UUID> {
        guard handle != nil, supplementRequest == nil else { throw phaseChanged }
        if workflow == nil { workflow = state }
        guard var workflow, workflow.revision == state.revision else { throw phaseChanged }
        // The old editor did not survive the process. Keep the last committed
        // text, but release its orphaned lock while the phase is still paused.
        if workflow.supplementQueue?.editing != nil {
            workflow.supplementQueue?.editing = nil
            try checkpoint(workflow)
        }
        let saved = (workflow.uploads ?? []) + (workflow.supplements ?? [])
        var consumed = Set<UUID>()
        for item in saved where consumed.insert(item.id).inserted && !current.userMessageIDs.contains(item.id) {
            try append(.userMessage(id: item.id, text: item.text, attachments: item.attachments))
        }
        // Only pre-queue versions emitted queued bubbles (no stored file digest).
        if workflow.supplementQueue == nil {
            let dropped = current.pendingMessageIDs.filter { !consumed.contains($0) }
            if !dropped.isEmpty { try append(.queuedMessagesDropped(ids: dropped)) }
        }
        try publishSupplements(recovering: true)
        return consumed
    }

    func readWorkflow() throws -> WorkflowState? {
        if let workflow { return workflow }
        let saved: WorkflowState? = try readJSON("workflow.json")
        if let saved, let queue = saved.supplementQueue {
            let ids = Set(queue.messages.map(\.id))
            guard ids.count == queue.messages.count, ids.isDisjoint(with: queue.deleted),
                  ids.isDisjoint(with: (saved.supplements ?? []).map(\.id)),
                  ids.isDisjoint(with: (saved.uploads ?? []).map(\.id)), ids.isDisjoint(with: saved.decisions.keys),
                  ids.isEmpty || Self.admission(saved) != nil,
                  queue.editing.map({ ids.contains($0) }) ?? true else { throw SessionStoreError.corrupt("workflow.json") }
            // The session skips recoverSupplements for an ended workflow. If
            // cancel committed just before a crash, clear its stale panel only.
            if handle != nil, saved.phase == .ended, let visible = current.pendingQueue, !visible.messages.isEmpty,
               visible.messages.allSatisfy({ queue.deleted.contains($0.id) }) {
                try append(.pendingQueue(.init(messages: [], paused: false)))
                supplementReplayBoundary = lastSeq - 1
            }
        }
        workflow = saved
        return saved
    }

    private func checkpoint(_ state: WorkflowState) throws {
        guard handle != nil else { throw phaseChanged }
        try writeAtomically(encoder.encode(state), name: "workflow.json")
        workflow = state
    }

    func saveWorkflow(_ state: WorkflowState) throws {
        // The worker's copy can predate concurrent edits, or even a successful
        // dequeue whose event write failed. Only this actor owns these fields.
        var saved = state
        if let old = try readWorkflow(), old.phase != .ended {
            saved.supplementQueue = old.supplementQueue
            saved.supplements = old.supplements
            if let queue = old.supplementQueue, !queue.messages.isEmpty {
                let pending = Set(queue.messages.map(\.id))
                guard pending.isDisjoint(with: state.decisions.keys) else { throw phaseChanged }
                if state.phase == .ended {
                    saved.supplementQueue = .init(deleted: queue.deleted.union(pending))
                } else {
                    // Only a validated same-phase retry may reset review batches.
                    let resetReview = state.batches == nil && old.choices.review != state.choices.review
                    guard old.phase == state.phase, Self.admission(state) != nil,
                          old.batches?.count == state.batches?.count || resetReview else { throw phaseChanged }
                }
            }
        }
        try checkpoint(saved)
        if supplementRequest != Self.admission(saved) {
            supplementRequest = nil
            finishEditWait()
        }
        try publishSupplements()
    }

    func readTranscript() throws -> [Message] {
        try readJSON("transcript.json") ?? []
    }

    private func readJSON<T: Decodable>(_ name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(T.self, from: Data(contentsOf: url))
    }

    private func writeAtomically(_ data: Data, name: String) throws {
        let url = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw SessionStoreError.io("could not write \(name)")
        }
        guard rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            throw SessionStoreError.io("could not replace \(name)")
        }
    }

    private static func makeDirectory(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw SessionStoreError.io("\(url.lastPathComponent) is not a folder") }
            return
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: - Reading & replay

    /// Single-pass opening scan: drops a torn trailing line and decodes only `Summary.kinds` plus the last line.
    static func scan(_ url: URL) throws -> (summary: Summary, length: Int, size: Int, decodes: Int) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try data.withUnsafeBytes { bytes in
            var summary = Summary()
            var decodes = 0
            func decode(_ line: Range<Int>) -> SessionEventRecord? {
                decodes += 1
                return try? decoder.decode(SessionEventRecord.self, from: Data(UnsafeRawBufferPointer(rebasing: bytes[line])))
            }
            var length = bytes.count
            while length > 0, bytes[length - 1] != newline {
                length -= 1
            }
            let last = lastLine(in: bytes, before: length)
            var number = 0
            try forEachLine(in: bytes, upTo: last?.lowerBound ?? 0) { line in
                number += 1
                if let kind = kind(of: UnsafeRawBufferPointer(rebasing: bytes[line])), !Summary.kinds.contains(kind) {
                    return
                }
                guard let record = decode(line) else { throw SessionStoreError.corrupt("line \(number)") }
                summary.add(record)
            }
            guard let last else { return (summary, length, bytes.count, decodes) }
            number += 1
            if let record = decode(last) {
                summary.add(record)
            } else if length < bytes.count {
                // The torn write is after this line, so this line itself is corrupt.
                throw SessionStoreError.corrupt("line \(number)")
            } else {
                length = last.lowerBound
                summary.lastSeq = 0
                if let previous = lastLine(in: bytes, before: length) {
                    guard let record = decode(previous) else { throw SessionStoreError.corrupt("line \(number - 1)") }
                    summary.lastSeq = record.seq
                }
            }
            return (summary, length, bytes.count, decodes)
        }
    }

    /// Reads the event case name from a sorted-key JSONL prefix (`{"date":"…","event":{"<case>":`) without decoding.
    static func kind(of line: UnsafeRawBufferPointer) -> String? {
        guard let base = line.baseAddress, line.count > dateKey.count,
              memcmp(base, dateKey, dateKey.count) == 0,
              let dateEnd = memchr(base + dateKey.count, Int32(quote), min(40, line.count - dateKey.count))
        else { return nil }
        let eventStart = base.distance(to: UnsafeRawPointer(dateEnd))
        let kindStart = eventStart + eventKey.count
        guard line.count > kindStart, memcmp(base + eventStart, eventKey, eventKey.count) == 0,
              let kindQuote = memchr(base + kindStart, Int32(quote), min(64, line.count - kindStart))
        else { return nil }
        let kindEnd = base.distance(to: UnsafeRawPointer(kindQuote))
        guard kindEnd > kindStart, kindEnd + 1 < line.count, line[kindEnd + 1] == UInt8(ascii: ":") else { return nil }
        let name = UnsafeRawBufferPointer(rebasing: line[kindStart ..< kindEnd])
        guard name.allSatisfy(isNameByte) else { return nil }
        return String(decoding: name, as: UTF8.self)
    }

    private static func isNameByte(_ b: UInt8) -> Bool {
        (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(b) || (UInt8(ascii: "A") ... UInt8(ascii: "Z")).contains(b) || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(b)
    }

    /// Streams records after `afterSeq` from the first `length` bytes in chunks; corrupt lines become inline error records.
    static func replay(_ url: URL, length: UInt64, afterSeq: UInt64, lastSeq: UInt64, to continuation: AsyncStream<SessionEventRecord>.Continuation, pausing pause: (@Sendable () async -> Void)?) async -> Int {
        var (decodes, seq): (Int, UInt64) = (0, 0)
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var (offset, carry): (UInt64, Data) = (0, Data())
            while offset < length {
                try Task.checkCancellation()
                guard let chunk = try file.read(upToCount: Int(min(UInt64(replayChunkBytes), length - offset))), !chunk.isEmpty else {
                    throw SessionStoreError.io("events.jsonl ended early")
                }
                offset += UInt64(chunk.count)
                carry.append(chunk)
                var records: [SessionEventRecord] = []
                let read = carry.withUnsafeBytes { bytes in
                    forEachLine(in: bytes, upTo: bytes.count) { line in
                        decodes += 1
                        let data = Data(UnsafeRawBufferPointer(rebasing: bytes[line]))
                        let record = (try? decoder.decode(SessionEventRecord.self, from: data))
                            ?? SessionEventRecord(seq: seq + 1, date: Date(), event: .error(message: "Part of this chat's history could not be read."))
                        seq = record.seq
                        records.append(record)
                    }
                }
                carry = carry.subdata(in: read ..< carry.count)
                for record in records where record.seq > afterSeq {
                    continuation.yield(record)
                }
                await pause?()
            }
        } catch is CancellationError {
            // Subscriber detached.
        } catch {
            if seq < lastSeq {
                continuation.yield(SessionEventRecord(seq: lastSeq, date: Date(), event: .error(message: "The rest of this chat's history could not be read: \(error.localizedDescription)")))
            }
        }
        return decodes
    }

    /// Reads all valid records (dropping a torn last line; throwing on earlier damage).
    static func readRecords(_ url: URL) throws -> (records: [SessionEventRecord], decodes: Int) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], 0) }
        let lines = try Data(contentsOf: url).split(separator: newline, omittingEmptySubsequences: true)
        var records: [SessionEventRecord] = []
        for (index, line) in lines.enumerated() {
            do {
                try records.append(decoder.decode(SessionEventRecord.self, from: Data(line)))
            } catch {
                if index == lines.count - 1 {
                    break
                }
                throw SessionStoreError.corrupt("line \(index + 1)")
            }
        }
        return (records, lines.count)
    }

    @discardableResult
    private static func forEachLine(in bytes: UnsafeRawBufferPointer, upTo end: Int, _ body: (Range<Int>) throws -> Void) rethrows -> Int {
        guard let base = bytes.baseAddress else { return 0 }
        var start = 0
        while start < end, let found = memchr(base + start, Int32(newline), end - start) {
            let stop = base.distance(to: UnsafeRawPointer(found))
            if stop > start {
                try body(start ..< stop)
            }
            start = stop + 1
        }
        return start
    }

    private static func lastLine(in bytes: UnsafeRawBufferPointer, before end: Int) -> Range<Int>? {
        var stop = end
        while stop > 0, bytes[stop - 1] == newline {
            stop -= 1
        }
        var start = stop
        while start > 0, bytes[start - 1] != newline {
            start -= 1
        }
        return start < stop ? start ..< stop : nil
    }
}
