@testable import ApelinAgentWorker
import struct ApelinProtocol.AgentQueueSnapshot
import struct ApelinProtocol.ApelinError
import struct ApelinProtocol.WorkflowModel
import struct ApelinProtocol.WorkflowRequest
import Foundation
import KWWKAgent
import KWWKAI
import Security
import Testing

@Suite("Session event log, coalescing, and replay")
struct SessionEventLogTests {
    @Test func workflowUploadRecovery() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let id = UUID().uuidString, message = UUID()
        let log = try Self.openLog(home, id)
        let model = WorkflowModel(provider: .openAI, model: "test")
        let request = WorkflowRequest(action: .start, design: model, implementation: model, review: model)
        var state = WorkflowState(requirement: "goal", choices: request)
        let file = try WorkflowFile.save(PromptFile(name: "goal.txt", mimeType: "text/plain", data: Data([65])), in: ScopedRoot(home.projectURL))
        state.uploads = [.init(id: message, text: "goal", files: [file])]
        try await log.saveWorkflow(state)
        await log.close()
        for _ in 0 ..< 2 {
            let reopened = try Self.openLog(home, id)
            let saved = try await reopened.readWorkflow()
            let checkpoint = try #require(saved)
            _ = try await reopened.recoverSupplements(checkpoint)
            let events = try await reopened.records(afterSeq: 0).map(\.event)
            #expect(events.filter { $0 == .userMessage(id: message, text: "goal", attachments: [file.attachment]) }.count == 1)
            await reopened.close()
        }
    }

    @Test func workflowQueueRecovery() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let id = UUID().uuidString
        let log = try Self.openLog(home, id)
        let model = WorkflowModel(provider: .openAI, model: "test")
        var request = WorkflowRequest(action: .start, design: model, implementation: model, review: model)
        let state = WorkflowState(requirement: "goal", choices: request)
        await log.openSupplements(for: state)
        request.action = .supplement
        request.revision = state.revision
        let first = UUID(), second = UUID()
        let root = try ScopedRoot(home.projectURL)
        let file = try WorkflowFile.save(PromptFile(name: "a.txt", mimeType: "text/plain", data: Data([65])), in: root)
        try await log.enqueueSupplement(.init(id: first, text: "taken", files: [file]), request: request)
        let removed = UUID()
        try await log.enqueueSupplement(.init(id: removed, text: "pending"), request: request)
        try await log.withdrawSupplement(removed)
        try await log.enqueueSupplement(.init(id: second, text: "pending"), request: request)
        let item = try await log.takeSupplement(for: state)
        #expect(item?.id == first)
        await log.close() // Interrupted before the user event.
        let reopened = try Self.openLog(home, id)
        let saved = try await reopened.readWorkflow()
        let checkpoint = try #require(saved)
        let consumed = try await reopened.recoverSupplements(checkpoint)
        #expect(consumed == Set([first]))
        let events = try await reopened.records(afterSeq: 0).map(\.event)
        #expect(events.contains(.queuedMessagesDropped(ids: [removed])))
        #expect(!events.contains(.queuedMessagesDropped(ids: [second])))
        let paused = AgentQueueSnapshot(messages: [.init(id: second, text: "pending", attachments: [])], paused: true)
        let opened = await reopened.opened
        #expect(opened.pendingQueue == paused)
        let boundary = try await reopened.replayBoundary()
        #expect(boundary == opened.lastSeq + 1)
        #expect(events.dropLast().last == .userMessage(id: first, text: "taken", attachments: [file.attachment]))
        let live = try await reopened.records(afterSeq: boundary).map(\.event)
        #expect(live == [.pendingQueue(paused)])
        let seq = await reopened.lastSeq
        _ = try await reopened.recoverSupplements(checkpoint)
        #expect(await reopened.lastSeq == seq)
        await #expect(throws: ApelinError.self) { _ = try await reopened.takeSupplement(for: checkpoint) }
        await #expect(throws: ApelinError.self) {
            try await reopened.manageSupplementQueue(.init(sessionID: id, action: .resume))
        }
        var retry = request
        retry.action = .retry
        let retried = try WorkflowState.decide(checkpoint, request: retry, text: "retry", id: UUID())
        try await reopened.saveWorkflow(retried)
        await reopened.openSupplements(for: retried)
        await #expect(throws: ApelinError.self) {
            try await reopened.enqueueSupplement(.init(id: UUID(), text: "late"), request: request)
        }
        request.revision = retried.revision
        for duplicate in [first, second, removed] {
            try await reopened.enqueueSupplement(.init(id: duplicate, text: "duplicate"), request: request) {
                throw SessionStoreError.io("duplicate saved attachments")
            }
        }
        #expect(try await reopened.takeSupplement(for: retried)?.id == second)
        #expect(try await reopened.takeSupplement(for: retried) == nil)
        await reopened.close()
        let again = try Self.openLog(home, id)
        let restored = try await again.readWorkflow()
        let final = try #require(restored)
        #expect(final.supplements?.map(\.id) == [first, second])
        _ = try await again.recoverSupplements(final)
        let emptyBoundary = try await again.replayBoundary()
        let liveEmpty = try await again.records(afterSeq: emptyBoundary).map(\.event)
        #expect(liveEmpty == [.pendingQueue(.init(messages: [], paused: false))])
        let logEvents = try await again.records(afterSeq: 0).map(\.event)
        #expect(logEvents.filter { $0 == .userMessage(id: first, text: "taken", attachments: [file.attachment]) }.count == 1)
        #expect(logEvents.filter { $0 == .userMessage(id: second, text: "pending", attachments: []) }.count == 1)
        await again.close()
    }

    private static func phase() -> (WorkflowState, WorkflowRequest) {
        let model = WorkflowModel(provider: .openAI, model: "test")
        var request = WorkflowRequest(action: .start, design: model, implementation: model, review: model)
        let state = WorkflowState(requirement: "goal", choices: request)
        request.action = .supplement
        request.revision = state.revision
        return (state, request)
    }

    @Test func workflowOrderSteerAndDelete() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let session = UUID().uuidString
        let log = try Self.openLog(home, session)
        let (state, request) = Self.phase()
        await log.openSupplements(for: state)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        for id in [a, b, c, d] {
            try await log.enqueueSupplement(.init(id: id, text: id.uuidString), request: request)
        }
        let seq = await log.lastSeq
        for order in [[a, b, c], [a, b, c, c], [a, b, c, UUID()], [a, b, c, d, d]] {
            await #expect(throws: ApelinError.self) {
                try await log.manageSupplementQueue(.init(sessionID: session, action: .reorder, order: order))
            }
        }
        await #expect(throws: ApelinError.self) {
            try await log.manageSupplementQueue(.init(sessionID: UUID().uuidString, action: .delete, messageID: a))
        }
        #expect(await log.lastSeq == seq)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .reorder, order: [c, b, d, a]))
        try await log.manageSupplementQueue(.init(sessionID: session, action: .delete, messageID: d))
        try await log.manageSupplementQueue(.init(sessionID: session, action: .steer, messageID: a))
        try await log.saveWorkflow(state) // Stale worker checkpoint must not overwrite queue changes.
        let saved = try await log.readWorkflow()
        #expect(saved?.supplementQueue?.messages.map(\.id) == [a, c, b])
        #expect(saved?.supplements == nil)
        let before = try await log.records(afterSeq: 0).map(\.event)
        #expect(before.allSatisfy { if case .pendingQueue = $0 { true } else { false } })
        try await log.dropSupplements()
        await log.close()

        let reopened = try Self.openLog(home, session)
        let loaded = try await reopened.readWorkflow()
        let checkpoint = try #require(loaded)
        _ = try await reopened.recoverSupplements(checkpoint)
        await reopened.openSupplements(for: checkpoint)
        try await reopened.enqueueSupplement(.init(id: d, text: "deleted"), request: request)
        for id in [a, c, b] {
            #expect(try await reopened.takeSupplement(for: checkpoint)?.id == id)
        }
        #expect(try await reopened.takeSupplement(for: checkpoint) == nil)
        let events = try await reopened.records(afterSeq: 0).map(\.event)
        #expect(events.last == .pendingQueue(AgentQueueSnapshot(messages: [], paused: false)))
        #expect(!events.contains(.queuedMessagesDropped(ids: [d])))
        await #expect(throws: ApelinError.self) {
            try await reopened.enqueueSupplement(.init(id: UUID(), text: "late"), request: request)
        }
        await reopened.close()
    }

    private static func waitForEditor(_ log: SessionEventLog) async throws {
        let until = ContinuousClock.now + .seconds(3)
        while !(await log.waitingForSupplementEdit) {
            guard ContinuousClock.now < until else { throw SessionStoreError.io("boundary did not wait for editor") }
            await Task.yield()
        }
    }

    @Test func workflowEditCharacterLimit() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let session = UUID().uuidString, id = UUID()
        let log = try Self.openLog(home, session)
        let (state, request) = Self.phase()
        await log.openSupplements(for: state)
        try await log.enqueueSupplement(.init(id: id, text: "original"), request: request)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: id))
        let seq = await log.lastSeq
        let limit = String(repeating: "字", count: 199_999) + "👩‍💻"
        do {
            try await log.manageSupplementQueue(.init(sessionID: session, action: .edit, messageID: id, text: limit + "!"))
            Issue.record("Accepted a 200,001-character follow-up")
        } catch let error as ApelinError {
            #expect(error.code == .badRequest)
        }
        let queue = try await log.readWorkflow()?.supplementQueue
        #expect(queue?.editing == id && queue?.messages.first?.text == "original")
        #expect(await log.lastSeq == seq)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .edit, messageID: id, text: limit))
        #expect(try await log.takeSupplement(for: state)?.text == limit)
        await log.close()
    }

    @Test(.timeLimit(.minutes(1))) func workflowEditBlocksBoundaryAndKeepsFiles() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let session = UUID().uuidString, a = UUID(), b = UUID()
        let log = try Self.openLog(home, session)
        let (state, request) = Self.phase()
        await log.openSupplements(for: state)
        let root = try ScopedRoot(home.projectURL)
        let file = try WorkflowFile.save(PromptFile(name: "a.txt", mimeType: "text/plain", data: Data([65])), in: root)
        try await log.enqueueSupplement(.init(id: a, text: "draft", files: [file]), request: request)
        try await log.enqueueSupplement(.init(id: b, text: "second"), request: request)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: a))
        let boundary = Task { try await log.takeSupplement(for: state) }
        defer { boundary.cancel() }
        try await Self.waitForEditor(log)
        await #expect(throws: ApelinError.self) {
            try await log.manageSupplementQueue(.init(sessionID: session, action: .resume, messageID: b))
        }
        await #expect(throws: ApelinError.self) {
            try await log.manageSupplementQueue(.init(sessionID: session, action: .steer, messageID: a))
        }
        var advanced = state
        advanced.phase = .approval
        await #expect(throws: ApelinError.self) { try await log.saveWorkflow(advanced) }
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: a))
        await #expect(throws: ApelinError.self) {
            try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: b))
        }
        #expect(await log.waitingForSupplementEdit)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .edit, messageID: a, text: "updated"))
        let item = try await boundary.value
        #expect(item?.id == a && item?.text == "updated")
        #expect(item?.attachments == [file.attachment])
        #expect(try item?.files?.first?.read(in: root).data == Data([65]))
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: b))
        await #expect(throws: ApelinError.self) {
            try await log.manageSupplementQueue(.init(sessionID: session, action: .edit, messageID: b, text: "  \n"))
        }
        try await log.manageSupplementQueue(.init(sessionID: session, action: .resume, messageID: b))
        #expect(try await log.takeSupplement(for: state)?.text == "second")
        await log.close()
    }

    @Test(.timeLimit(.minutes(1))) func workflowSteerPastEditorAndCancelWorkflow() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let session = UUID().uuidString, a = UUID(), b = UUID()
        let log = try Self.openLog(home, session)
        let (state, request) = Self.phase()
        await log.openSupplements(for: state)
        try await log.enqueueSupplement(.init(id: a, text: "held"), request: request)
        try await log.enqueueSupplement(.init(id: b, text: "urgent"), request: request)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: a))
        let boundary = Task { try await log.takeSupplement(for: state) }
        defer { boundary.cancel() }
        try await Self.waitForEditor(log)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .steer, messageID: b))
        #expect(try await boundary.value?.id == b)
        let next = Task { try await log.takeSupplement(for: state) }
        defer { next.cancel() }
        try await Self.waitForEditor(log)
        next.cancel()
        await #expect(throws: CancellationError.self) { _ = try await next.value }
        try await log.dropSupplements()
        var cancel = request
        cancel.action = .cancel
        let ended = try WorkflowState.decide(state, request: cancel, text: "cancel", id: UUID())
        try await log.saveWorkflow(ended)
        let saved = try await log.readWorkflow()
        #expect(saved?.supplementQueue?.messages.isEmpty == true)
        #expect(saved?.supplements?.map(\.id) == [b])
        let events = try await log.records(afterSeq: 0).map(\.event)
        #expect(events.last == .pendingQueue(.init(messages: [], paused: false)))
        await log.close()
        let url = home.dataRoot.sessions.appendingPathComponent(session).appendingPathComponent("events.jsonl")
        let data = try Data(contentsOf: url)
        let previous = try #require(data.dropLast().lastIndex(of: 10))
        try Data(data[...previous]).write(to: url)
        let reopened = try Self.openLog(home, session)
        #expect(try await reopened.readWorkflow()?.phase == .ended)
        let repaired = try await reopened.records(afterSeq: 0).map(\.event)
        #expect(repaired == events)
        let opened = await reopened.opened
        let historyEnd = try await reopened.replayBoundary()
        #expect(historyEnd == opened.lastSeq)
        let live = try await reopened.records(afterSeq: historyEnd).map(\.event)
        #expect(live == [.pendingQueue(.init(messages: [], paused: false))])
        await reopened.close()
    }

    @Test(.timeLimit(.minutes(1))) func workflowAbortAndRecoveryDuringEdit() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let session = UUID().uuidString, id = UUID()
        let log = try Self.openLog(home, session)
        let (state, request) = Self.phase()
        await log.openSupplements(for: state)
        try await log.enqueueSupplement(.init(id: id, text: "original"), request: request)
        try await log.manageSupplementQueue(.init(sessionID: session, action: .hold, messageID: id))
        let boundary = Task { try await log.takeSupplement(for: state) }
        defer { boundary.cancel() }
        try await Self.waitForEditor(log)
        try await log.dropSupplements()
        await #expect(throws: ApelinError.self) { _ = try await boundary.value }
        var paused = state
        paused.revision = UUID()
        try await log.saveWorkflow(paused)
        await log.close()
        // Simulate a crash between checkpoint rename and snapshot publication.
        let url = home.dataRoot.sessions.appendingPathComponent(session).appendingPathComponent("events.jsonl")
        try Data().write(to: url)
        let reopened = try Self.openLog(home, session)
        let saved = try await reopened.readWorkflow()
        let checkpoint = try #require(saved)
        let consumed = try await reopened.recoverSupplements(checkpoint)
        #expect(consumed.isEmpty)
        let events = try await reopened.records(afterSeq: 0).map(\.event)
        #expect(events == [.pendingQueue(.init(messages: [.init(id: id, text: "original", attachments: [])], paused: true))])
        await #expect(throws: ApelinError.self) { _ = try await reopened.takeSupplement(for: checkpoint) }
        await reopened.openSupplements(for: checkpoint)
        await #expect(throws: ApelinError.self) { _ = try await reopened.takeSupplement(for: state) }
        #expect(try await reopened.takeSupplement(for: checkpoint)?.id == id)
        await reopened.close()
    }

    @Test
    func `replay cursor, reopen continuity, permissions, path guard, and keychain query`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let id = UUID().uuidString
        let log = try Self.openLog(home, id)
        for index in 1 ... 5 {
            try await log.append(.steered(text: "\(index)"))
        }
        #expect(await log.lastSeq == 5)

        let stream = try await log.attach(afterSeq: 3)
        try await log.append(.finished(reason: .completed))
        let received = await Self.collect(stream) { $0.count == 3 }
        #expect(received.map(\.seq) == [4, 5, 6] && received.last?.event == .finished(reason: .completed))
        await log.close()

        let reopened = try Self.openLog(home, id)
        #expect(await reopened.lastSeq == 6)
        try await reopened.append(.error(message: "x"))
        #expect(try await reopened.records(afterSeq: 0).map(\.seq) == Array(1 ... 7))
        await reopened.close()

        let file = home.dataRoot.sessions.appendingPathComponent(id).appendingPathComponent("events.jsonl")
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        for bad in ["../x", "abc", "", "\(UUID().uuidString)/.."] {
            #expect(throws: SessionStoreError.self) { _ = try Self.openLog(home, bad) }
        }

        let source = KeychainCredentialSource(accessGroup: "TEAMID.wiki.qaq.apelin")
        let query = source.itemQuery(CredentialProviderID.githubCopilot)
        #expect(query[kSecAttrService as String] as? String == "wiki.qaq.apelin.agent" && query[kSecAttrAccount as String] as? String == "github-copilot")
        #expect(query[kSecAttrAccessGroup as String] as? String == "TEAMID.wiki.qaq.apelin" && (query[kSecAttrSynchronizable as String] as? Bool) == false)
        #expect(source.writeAttributes(Data())[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test
    func `torn tails, corrupt mid-log lines, unsorted keys, and summary kinds`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }

        // Both unterminated partial JSON and newline-terminated corrupt tails recover cleanly.
        let tornCases: [(AgentSessionEvent, String, Bool, AgentSessionEvent)] = [
            (.textDelta("a"), #"{"seq":2,"da"#, false, .textDelta("b")),
            (.thinkingDelta("a"), #"{"date":"2027-01-15T08:00:00Z","event":{"textDelta":{"_0":"b"#, true, .finished(reason: .completed)),
        ]
        for (initial, raw, newline, next) in tornCases {
            let tid = try SyntheticLog.write(in: home) { try $0.append(initial); $0.appendRaw(raw, newline: newline) }
            let log = try Self.openLog(home, tid)
            #expect(await log.lastSeq == 1)
            try await log.append(next)
            let recs = try await log.records(afterSeq: 0)
            #expect(recs.map(\.seq) == [1, 2] && recs.map(\.event) == [initial, next])
            await log.close()
        }

        // Damaged non-summary mid-log line replays as an error while strict reads reject it.
        let midID = try SyntheticLog.write(in: home) {
            try $0.append(.userMessage(id: UUID(), text: "Hello", attachments: [])); try $0.append(.thinkingDelta("a"))
            $0.appendRaw(#"{"date":"2027-01-15T08:00:00Z","event":{"thinkingDelta":{"_0":"brok},"seq":3}"#); try $0.append(.thinkingDelta("b"))
        }
        let midLog = try Self.openLog(home, midID)
        #expect(await midLog.lastSeq == 4)
        let stream = try await midLog.attach(afterSeq: 0)
        try await midLog.append(.finished(reason: .completed))
        let replayed = await Self.collect(stream) { $0.last?.seq == 5 }
        #expect(replayed.map(\.seq) == [1, 2, 3, 4, 5] && replayed[2].event == .error(message: "Part of this chat's history could not be read.") && replayed[3].event == .thinkingDelta("b"))
        await #expect(throws: SessionStoreError.corrupt("line 3")) { _ = try await midLog.records(afterSeq: 0) }
        await midLog.close()

        // Unsorted keys fall back to full decode; damaged summary-needed line stops the open.
        let messageID = UUID()
        let unsortedID = try SyntheticLog.write(in: home) {
            $0.appendRaw(#"{"seq":1,"event":{"userMessage":{"id":"\#(messageID.uuidString)","text":"Hi","attachments":[]}},"date":"2027-01-15T08:00:00Z"}"#); try $0.append(.thinkingDelta("a"))
        }
        let opened = try Self.openLog(home, unsortedID)
        let (openedIDs, openedDecodes) = await (opened.opened.userMessageIDs, opened.decodes)
        #expect(openedIDs == [messageID] && openedDecodes == 2)
        await opened.close()

        let damagedID = try SyntheticLog.write(in: home) {
            try $0.append(.thinkingDelta("a")); $0.appendRaw(#"{"date":"2027-01-15T08:00:00Z","event":{"userMessage":{"id":"not an id"}},"seq":2}"#); try $0.append(.thinkingDelta("b"))
        }
        #expect(throws: SessionStoreError.corrupt("line 2")) { _ = try Self.openLog(home, damagedID) }

        // Summary kinds match the JSON encoder's spelling.
        func kind(_ event: AgentSessionEvent) throws -> String? {
            try SyntheticLog.encoder.encode(SessionEventRecord(seq: 7, date: Date(), event: event)).withUnsafeBytes { SessionEventLog.kind(of: $0) }
        }
        let needed: [AgentSessionEvent] = [
            .userMessage(id: UUID(), text: "Hi", attachments: []), .userMessageQueued(id: UUID(), text: "More", attachments: []),
            .queuedMessagesDropped(ids: [UUID()]), .pendingQueue(.init(messages: [], paused: false)),
            .titleUpdated("A title"), .approvalRequested(Self.approval("asked")),
            .approvalResolved(requestID: "asked", decision: .deny(reason: "no")),
        ]
        let names = try needed.map(kind)
        #expect(Set(names.compactMap(\.self)) == SessionEventLog.Summary.kinds && !names.contains(nil))
        for event: AgentSessionEvent in [.thinkingDelta("a"), .textDelta("b"), .received(tokens: 3), .messageStarted, .finished(reason: .completed)] {
            let name = try #require(try kind(event)); #expect(!SessionEventLog.Summary.kinds.contains(name))
        }
        #expect(try kind(.thinkingDelta("x")) == "thinkingDelta")
    }

    @Test(.timeLimit(.minutes(1)))
    func `deltas coalesce across stream switches, 512 UTF-8 bytes, deadlines, and long provider streams`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let id = UUID().uuidString
        let log = try Self.openLog(home, id)
        for event: AgentSessionEvent in [.thinkingDelta("Let me "), .thinkingDelta("look.")] {
            try await log.append(event)
        }
        #expect(await log.lastSeq == 0)
        try await log.append(.toolCallPreparing)
        #expect(await log.lastSeq == 2)
        for event: AgentSessionEvent in [.textDelta("Here"), .textDelta(" it is."), .thinkingDelta("And")] {
            try await log.append(event)
        }
        await log.close()
        let reopened = try Self.openLog(home, id)
        let coalesced = try await reopened.records(afterSeq: 0)
        #expect(coalesced.map(\.seq) == [1, 2, 3, 4] && coalesced.map(\.event) == [.thinkingDelta("Let me look."), .toolCallPreparing, .textDelta("Here it is."), .thinkingDelta("And")])
        await reopened.close()

        let sized = try Self.openLog(home), sizedStream = try await sized.attach(afterSeq: 0)
        for _ in 1 ... 85 {
            try await sized.append(.thinkingDelta("思考"))
        } // 510 UTF-8 bytes
        #expect(await sized.lastSeq == 0)
        try await sized.append(.thinkingDelta("思考")) // 516 UTF-8 bytes
        #expect(await sized.lastSeq == 1)
        try await sized.append(.thinkingDelta("尾")) // flushed at deadline
        let sizedRecords = await Self.collect(sizedStream) { $0.count == 2 }
        #expect(sizedRecords.map(\.seq) == [1, 2] && sizedRecords.map(\.event) == [.thinkingDelta(String(repeating: "思考", count: 86)), .thinkingDelta("尾")])
        await sized.close()

        let faux = await registerFauxProvider(RegisterFauxProviderOptions(tokenSize: FauxTokenSize(min: 1, max: 1)))
        defer { faux.unregister() }
        let (thinking, text) = (String(repeating: "Weigh this. ", count: 1667), String(repeating: "答案在这里。 ", count: 715))
        faux.setResponses([.message(fauxAssistantMessage(blocks: [fauxThinking(thinking), fauxText(text)]))])
        let session = try await home.session(provider: .registered(faux.getModel())), stream = try await session.events(afterSeq: 0)
        let started = ContinuousClock.now
        try await session.prompt("Explain it at length.")
        _ = await Self.collect(stream) {
            if case .finished = $0.last?.event {
                true
            } else {
                false
            }
        }
        let streamed = ContinuousClock.now - started
        await session.waitForIdle()
        let records = try await session.log.records(afterSeq: 0)
        await session.close()

        let events = records.map(\.event)
        let joinedThinking = events.compactMap {
            if case let .thinkingDelta(s) = $0 {
                s
            } else {
                nil
            }
        }.joined()
        let joinedText = events.compactMap {
            if case let .textDelta(s) = $0 {
                s
            } else {
                nil
            }
        }.joined()
        let isDelta: (AgentSessionEvent) -> Bool = {
            if case .textDelta = $0 {
                true
            } else if case .thinkingDelta = $0 {
                true
            } else {
                false
            }
        }
        let firstDelta = try #require(events.firstIndex(where: isDelta)), lastDelta = try #require(events.lastIndex(where: isDelta))
        let lastThinking = try #require(events.lastIndex {
            if case .thinkingDelta = $0 {
                true
            } else {
                false
            }
        })
        let firstText = try #require(events.firstIndex {
            if case .textDelta = $0 {
                true
            } else {
                false
            }
        })
        let startedIdx = try #require(events.firstIndex(of: .messageStarted)), finishedIdx = try #require(events.firstIndex(of: .messageFinished(text: text)))
        #expect(joinedThinking == thinking && joinedText == text && startedIdx < firstDelta && lastThinking < firstText && finishedIdx > lastDelta)
        #expect(records.map(\.seq) == Array(1 ... UInt64(records.count)))
        let deltaRecords = events.count(where: isDelta), counts = events.count {
            if case .received = $0 {
                true
            } else {
                false
            }
        }
        let bound = thinking.utf8.count / 512 + text.utf8.count / 512 + 3 + counts + Int(streamed / SessionEventLog.recordDeadline) + 1
        #expect(deltaRecords <= bound && deltaRecords * 20 < (thinking.count + 3) / 4 + (text.count + 3) / 4)
    }

    @Test(.timeLimit(.minutes(1)))
    func `long log decodes only needed lines on open, replays once, and never blocks appends`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let (first, second) = (UUID(), UUID())
        let (answered, abandoned) = (Self.approval("answered"), Self.approval("abandoned"))
        let needed: [Int: AgentSessionEvent] = [
            1: .userMessage(id: first, text: "Write a long essay.", attachments: []), 900: .titleUpdated("A long essay"),
            20000: .approvalRequested(answered), 20010: .approvalResolved(requestID: answered.id, decision: .approve(.once)),
            35000: .userMessage(id: second, text: "Go on.", attachments: []), 45000: .approvalRequested(abandoned),
        ]
        let lines = 50000
        let sessionID = try SyntheticLog.write(in: home) { for seq in 1 ... lines {
            try $0.append(needed[seq] ?? Self.streamed(seq))
        } }

        let session = try await home.session(id: sessionID, provider: .registered(faux.getModel()), mode: .confirm)
        let (opening, seq) = await (session.log.decodes, session.log.lastSeq)
        #expect(opening <= needed.count + 1 && seq == UInt64(lines) + 1)
        try await session.prompt("Go on.", messageID: second)
        #expect(await session.log.lastSeq == seq)

        let stream = try await session.events(afterSeq: 0)
        try await session.log.append(.notice(title: nil, body: "after the attach"))
        let replayed = await Self.collect(stream) {
            if case .notice = $0.last?.event {
                true
            } else {
                false
            }
        }
        let (totalDecodes, summary) = await (session.log.decodes, session.log.opened)
        #expect(replayed.map(\.seq) == Array(1 ... seq + 1) && totalDecodes == opening + Int(seq))
        #expect(summary == SessionEventLog.Summary(Array(replayed.prefix(lines))) && summary.userMessageIDs == [first, second] && summary.openApprovals == [abandoned.id])
        let closing = replayed.filter { $0.event == .approvalResolved(requestID: abandoned.id, decision: .deny(reason: "the session restarted")) }
        #expect(closing.map(\.seq) == [UInt64(lines) + 1])
        await session.close()

        let reopened = try await home.session(id: sessionID, provider: .registered(faux.getModel()), mode: .confirm)
        let (rDecodes, rApprovals, rSeq) = await (reopened.log.decodes, reopened.log.opened.openApprovals, reopened.log.lastSeq)
        #expect(rDecodes <= needed.count + 2 && rApprovals.isEmpty && rSeq == seq + 1)
        await reopened.close()

        let chunkLines = 30000
        let concurrentID = try SyntheticLog.write(in: home) { for seq in 1 ... chunkLines {
            try $0.append(Self.streamed(seq))
        } }
        let log = try Self.openLog(home, concurrentID)
        let gate = ReplayGate()
        let gatedStream = try await log.attach(afterSeq: 0, pausing: { await gate.pause() })
        await gate.waitUntilPaused()
        try await log.append(.notice(title: nil, body: "written meanwhile"))
        let (pausedSeq, pausedCount) = await (log.lastSeq, gate.pauses)
        #expect(pausedSeq == UInt64(chunkLines) + 1 && pausedCount == 1)
        await gate.open()
        let gated = await Self.collect(gatedStream) { $0.last?.seq == UInt64(chunkLines) + 1 }
        let finalPauses = await gate.pauses
        #expect(gated.map(\.seq) == Array(1 ... UInt64(chunkLines) + 1) && gated.last?.event == .notice(title: nil, body: "written meanwhile") && finalPauses > 1)
        await log.close()
    }

    private static func openLog(_ home: TemporaryHome, _ id: String = UUID().uuidString) throws -> SessionEventLog {
        try SessionEventLog(sessionsRoot: home.dataRoot.sessions, sessionID: id)
    }

    private static func collect(_ stream: AsyncStream<SessionEventRecord>, until done: ([SessionEventRecord]) -> Bool) async -> [SessionEventRecord] {
        var out: [SessionEventRecord] = []
        for await record in stream {
            out.append(record); if done(out) {
                break
            }
        }
        return out
    }

    private static func streamed(_ seq: Int) -> AgentSessionEvent {
        switch seq % 1000 {
        case 2: .messageStarted
        case 999: .messageFinished(text: "Done.")
        case let p where p % 100 == 50: .received(tokens: seq)
        case 950 ..< 999: .textDelta("word ")
        default: .thinkingDelta("hmm, ")
        }
    }

    private static func approval(_ id: String) -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: "call-\(id)", tool: "apelin_package_remove", arguments: "{}", workingDirectory: "/", projectID: "project", fingerprint: id, reason: "Remove it", detail: .none, allowsSessionScope: false)
    }

    private struct SyntheticLog {
        static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
        private var data = Data(), lines = 0, templates: [AgentSessionEvent: Data] = [:]
        private let date = Date(timeIntervalSince1970: 1_800_000_000)

        static func write(in home: TemporaryHome, sessionID: String = UUID().uuidString, _ build: (inout SyntheticLog) throws -> Void) throws -> String {
            var log = SyntheticLog(); try build(&log)
            let dir = home.dataRoot.sessions.appendingPathComponent(sessionID, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try log.data.write(to: dir.appendingPathComponent("events.jsonl"))
            return sessionID
        }

        mutating func append(_ event: AgentSessionEvent) throws {
            lines += 1
            if templates[event] == nil {
                let line = try Self.encoder.encode(SessionEventRecord(seq: 0, date: date, event: event))
                guard line.suffix(8) == Data(#""seq":0}"#.utf8) else { throw SessionStoreError.corrupt("an unexpected layout") }
                templates[event] = line.prefix(line.count - 2)
            }
            data.append(templates[event]!); data.append(contentsOf: "\(lines)}\n".utf8)
        }

        mutating func appendRaw(_ line: String, newline: Bool = true) {
            lines += 1; data.append(contentsOf: line.utf8); if newline {
                data.append(0x0A)
            }
        }
    }

    private actor ReplayGate {
        private(set) var pauses = 0
        private var isOpen = false, held: CheckedContinuation<Void, Never>?, watchers: [CheckedContinuation<Void, Never>] = []

        func pause() async {
            pauses += 1; watchers.forEach { $0.resume() }; watchers = []
            if !isOpen {
                await withCheckedContinuation { held = $0 }
            }
        }

        func waitUntilPaused() async {
            if pauses == 0 {
                await withCheckedContinuation { watchers.append($0) }
            }
        }

        func open() {
            isOpen = true; held?.resume(); held = nil
        }
    }
}
