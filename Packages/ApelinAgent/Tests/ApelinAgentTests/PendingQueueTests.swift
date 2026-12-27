@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import KWWKAgent
import KWWKAI
import Testing

@Suite("Durable ordinary input queue")
struct PendingQueueTests {
    @Test
    func `queued provider selection round trips every account and compatible endpoint`() throws {
        let providers = AgentProvider.allCases + AgentProvider.allCases.map { AgentProvider.account($0, 2) }
            + AgentProvider.endpointNumbers.map { AgentProvider.openAICompatibleEndpoint($0) }
        for provider in providers {
            let mapped = try AgentWorker.provider(AgentOpenRequest(provider: provider, model: "queue-model"))
            let choice = PendingQueue.Selection(provider: mapped, group: nil, thinking: "high", tier: "priority", limits: nil)
            let restored = try JSONDecoder().decode(PendingQueue.Selection.self, from: JSONEncoder().encode(choice))
            #expect(restored.wireProvider == provider)
            #expect(restored.provider.modelID == "queue-model")
        }
    }

    private static func snapshots(_ session: AgentSession) async throws -> [AgentQueueSnapshot] {
        try await session.log.records(afterSeq: 0).compactMap {
            if case let .pendingQueue(snapshot) = $0.event { return snapshot }
            return nil
        }
    }

    private static func turns(_ session: AgentSession) async throws -> [AgentSessionEvent] {
        try await session.log.records(afterSeq: 0).compactMap {
            switch $0.event {
            case .userMessage, .finished, .queuedMessagesDropped, .userMessageQueued: $0.event
            default: nil
            }
        }
    }

    @Test
    func `automatic mode restores the previous choice unless full was explicitly selected`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let session = try await home.session(provider: .registered(faux.getModel()), mode: .confirm)
        await session.applyRunMode(.auto, approvalMode: nil)
        await session.applyRunMode(.auto, approvalMode: nil)
        await session.applyRunMode(.build, approvalMode: nil)
        #expect(try await session.log.readMetadata()?.mode == .confirm)
        await session.applyRunMode(.auto, approvalMode: nil)
        await session.setApprovalMode(.full)
        await session.applyRunMode(.build, approvalMode: nil)
        #expect(try await session.log.readMetadata()?.mode == .full)
        await session.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a queued build respects a settings change made during an automatic run`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        faux.setResponses([
            .factory { _, _, _, _ in
                entered.continuation.yield()
                for await _ in release.stream { break }
                return fauxAssistantMessage("first")
            },
            .message(fauxAssistantMessage("second")),
        ])
        let session = try await home.session(provider: .registered(faux.getModel()), mode: .relaxed)
        try await session.prompt("automatic", runMode: .auto)
        for await _ in entered.stream { break }
        let id = UUID()
        try await session.prompt("next", messageID: id, runMode: .build)
        #expect(try await session.log.readMetadata()?.mode == .full)
        await session.setApprovalMode(.confirm)
        release.continuation.yield()
        await session.waitForIdle()
        #expect(try await session.log.readMetadata()?.mode == .confirm)
        #expect(try await Self.turns(session) == [
            .finished(reason: .completed), .userMessage(id: id, text: "next", attachments: []), .finished(reason: .completed),
        ])
        await session.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a held head blocks subsequent turns and each resume starts exactly one FIFO run per item`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let entered = AsyncStream<Void>.makeStream()
        let released = AsyncStream<Void>.makeStream()
        defer { released.continuation.finish() }
        faux.setResponses([
            .factory { _, _, _, _ in
                entered.continuation.yield()
                for await _ in released.stream { break }
                return fauxAssistantMessage("one")
            },
            .message(fauxAssistantMessage("two")), .message(fauxAssistantMessage("three")),
        ])
        let session = try await home.session(provider: .registered(faux.getModel()))
        let (first, a, b, gone) = (UUID(), UUID(), UUID(), UUID())
        let firstTurn: [AgentSessionEvent] = [.userMessage(id: first, text: "start", attachments: []), .finished(reason: .completed)]
        try await session.prompt("start", messageID: first)
        for await _ in entered.stream { break }
        try await session.prompt("A", messageID: a)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 8 {
                group.addTask { try await session.prompt("B", messageID: b) }
            }
            try await group.waitForAll()
        }
        try await session.prompt("B again", messageID: b)
        try await session.prompt("delete", messageID: gone)
        try await session.manageQueue(.init(sessionID: session.id, action: .delete, messageID: gone))
        try await session.prompt("do not resurrect", messageID: gone)
        let before = try await Self.snapshots(session)
        #expect(before.count == 4 && before.last?.messages.map(\.id) == [a, b])
        for invalid in [[a], [a, a], [a, UUID()], [a, b, gone]] {
            await #expect(throws: ApelinError.self) {
                try await session.manageQueue(.init(sessionID: session.id, action: .reorder, order: invalid))
            }
        }
        #expect(try await Self.snapshots(session) == before)
        try await session.manageQueue(.init(sessionID: session.id, action: .reorder, order: [b, a]))
        await #expect(throws: ApelinError.self) {
            try await session.manageQueue(.init(sessionID: session.id, action: .edit, messageID: b, text: "stale save"))
        }
        try await session.manageQueue(.init(sessionID: session.id, action: .hold, messageID: b))
        for action in [AgentQueueRequest.Action.hold, .resume] {
            await #expect(throws: ApelinError.self) {
                try await session.manageQueue(.init(sessionID: session.id, action: action, messageID: a))
            }
        }
        await #expect(throws: ApelinError.self) {
            try await session.manageQueue(.init(sessionID: session.id, action: .steer, messageID: b))
        }
        await #expect(throws: ApelinError.self) {
            try await session.manageQueue(.init(sessionID: session.id, action: .edit, messageID: b, text: " \n"))
        }
        let editing = try await Self.snapshots(session)
        await #expect(throws: ApelinError.self) {
            try await session.manageQueue(.init(sessionID: session.id, action: .edit, messageID: b, text: String(repeating: "字", count: 200_001)))
        }
        #expect(try await Self.snapshots(session) == editing)
        #expect(editing.last?.messages.first?.editing == true)
        released.continuation.yield()
        await session.waitForIdle()
        #expect(try await Self.turns(session) == firstTurn)
        await #expect(throws: ApelinError.self) {
            try await session.manageQueue(.init(sessionID: session.id, action: .steer, messageID: a))
        }
        try await session.manageQueue(.init(sessionID: session.id, action: .resume))
        await session.waitForIdle()
        #expect(try await Self.turns(session) == firstTurn)
        // A lost cancel request must not strand the head when the editor reopens.
        try await session.manageQueue(.init(sessionID: session.id, action: .hold, messageID: b))
        #expect(try await Self.snapshots(session).last == editing.last)
        try await session.manageQueue(.init(sessionID: session.id, action: .resume, messageID: b))
        await session.waitForIdle()
        let expected = firstTurn + [
            .userMessage(id: b, text: "B", attachments: []), .finished(reason: .completed),
            .userMessage(id: a, text: "A", attachments: []), .finished(reason: .completed),
        ]
        #expect(try await Self.turns(session) == expected)
        #expect(try await Self.snapshots(session).last == AgentQueueSnapshot())
        let cursor = await session.log.lastSeq
        await session.close()
        let reopened = try await home.session(id: session.id, provider: .registered(faux.getModel()))
        let boundary = try await reopened.replayBoundary()
        let restored = try await reopened.log.records(afterSeq: max(cursor, boundary)).map(\.event)
        #expect(restored.contains(.pendingQueue(AgentQueueSnapshot())))
        for id in [first, a, b, gone] { try await reopened.prompt("retry", messageID: id) }
        await reopened.waitForIdle()
        #expect(try await Self.turns(reopened) == expected)
        await reopened.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func `ordinary queue and workflow are mutually exclusive even across a stop and reopen`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let ordinary = AsyncStream<Void>.makeStream(), phase = AsyncStream<Void>.makeStream()
        let releaseOrdinary = AsyncStream<Void>.makeStream(), releasePhase = AsyncStream<Void>.makeStream()
        defer { releaseOrdinary.continuation.finish(); releasePhase.continuation.finish() }
        faux.setResponses([
            .factory { _, _, _, _ in
                ordinary.continuation.yield()
                for await _ in releaseOrdinary.stream { break }
                return fauxAssistantMessage("done")
            },
            .factory { _, _, _, _ in
                phase.continuation.yield()
                for await _ in releasePhase.stream { break }
                return fauxAssistantMessage("draft")
            },
        ])
        let session = try await home.session(provider: .registered(faux.getModel()))
        let waiting = UUID(), follow = UUID()
        try await session.prompt("ordinary")
        for await _ in ordinary.stream { break }
        try await session.prompt("waiting", messageID: waiting)
        try await session.manageQueue(.init(sessionID: session.id, action: .hold, messageID: waiting))
        releaseOrdinary.continuation.yield()
        await session.waitForIdle()
        let model = WorkflowModel(provider: .openAI, model: faux.getModel().id)
        let start = WorkflowRequest(action: .start, design: model, implementation: model, review: model)
        let prompt = AgentPromptRequest(sessionID: session.id, text: "goal", messageID: UUID(), workflow: start)
        await #expect(throws: ApelinError.self) {
            try await session.workflow(start, prompt: prompt, credentials: DeliveredCredentialSource())
        }
        #expect(try await session.log.readWorkflow() == nil)
        try await session.manageQueue(.init(sessionID: session.id, action: .delete, messageID: waiting))
        let directory = await session.log.directory
        let file = directory.appendingPathComponent("pending.json")
        let ordinaryState = try Data(contentsOf: file)
        try await session.workflow(start, prompt: prompt, credentials: DeliveredCredentialSource())
        for await _ in phase.stream { break }
        await #expect(throws: ApelinError.self) { try await session.beginOrdinarySend() }
        await #expect(throws: ApelinError.self) { try await session.prompt("blocked", messageID: UUID()) }
        var request = start
        request.action = .supplement
        request.revision = try await session.log.readWorkflow()?.revision
        let input = AgentPromptRequest(sessionID: session.id, text: "follow", messageID: follow, workflow: request)
        try await session.workflow(request, prompt: input, credentials: DeliveredCredentialSource())
        try await session.manageQueue(.init(sessionID: session.id, action: .hold, messageID: follow))
        releasePhase.continuation.yield()
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await session.log.waitingForSupplementEdit) {
            guard ContinuousClock.now < deadline else {
                await session.close()
                throw SessionStoreError.io("workflow did not wait for the editor")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        await session.abort()
        await session.waitForIdle()
        #expect(await session.log.waitingForSupplementEdit == false)
        let held = AgentQueueItem(id: follow, text: "follow", editing: true)
        let paused = AgentQueueSnapshot(messages: [held], paused: true)
        let before = try await Self.snapshots(session)
        #expect(before.last == paused)
        #expect(try await Self.turns(session).last == .finished(reason: .aborted))
        let checkpoint = try #require(try await session.log.readWorkflow())
        let cursor = await session.log.lastSeq
        await session.close()

        let reopened = try await home.session(id: session.id, provider: .registered(faux.getModel()))
        let restored = AgentQueueSnapshot(messages: [.init(id: follow, text: "follow")], paused: true)
        #expect(try await Self.snapshots(reopened) == before + [restored])
        let tail = try await reopened.log.records(afterSeq: cursor).map(\.event)
        let statuses = tail.compactMap { event -> String? in
            guard case let .workflowStatus(value) = event else { return nil }
            return value
        }
        try #require(statuses.count == 1)
        let status = try JSONDecoder().decode(WorkflowStatus.self, from: Data(statuses[0].utf8))
        #expect(status.revision == checkpoint.revision && status.phase == checkpoint.phase.rawValue)
        #expect(status.choices == checkpoint.choices && status.checkpoint == checkpoint.checkpoint)
        #expect(try await reopened.log.readWorkflow()?.revision == checkpoint.revision)
        let queueIndex = try #require(tail.firstIndex(of: .pendingQueue(restored)))
        let statusIndex = try #require(tail.firstIndex(of: .workflowStatus(statuses[0])))
        #expect(queueIndex < statusIndex)
        #expect(!tail.contains { if case .userMessageQueued = $0 { return true }; return false })
        await #expect(throws: ApelinError.self) { try await reopened.prompt("still blocked", messageID: UUID()) }
        try await reopened.manageQueue(.init(sessionID: reopened.id, action: .delete, messageID: follow))
        #expect(try await reopened.log.readWorkflow()?.supplementQueue?.deleted.contains(follow) == true)
        #expect(try await Self.snapshots(reopened) == before + [restored, AgentQueueSnapshot()])
        #expect(try Data(contentsOf: file) == ordinaryState)
        await reopened.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func `reopening pauses intact attachments and restores the queued model instead of the new default`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let initial = await registerFauxProvider()
        let other = await registerFauxProvider()
        defer { initial.unregister(); other.unregister() }
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let seen = LockedBox("")
        initial.setResponses([
            .factory { _, _, _, _ in
                entered.continuation.yield()
                for await _ in release.stream { break }
                return fauxAssistantMessage("first")
            },
            .factory { context, _, _, _ in
                if case let .user(user)? = context.messages.last, case let .text(text)? = user.content.first {
                    seen.withValue { $0 = text.text }
                }
                return fauxAssistantMessage("second")
            },
        ])
        let first = try await home.session(provider: .registered(initial.getModel()))
        let id = UUID()
        try await first.prompt("first")
        for await _ in entered.stream { break }
        #expect(await first.canConfigureModel == false)
        let file = PromptFile(name: "notes.md", mimeType: "text/markdown", data: Data("test".utf8))
        try await first.prompt("before", messageID: id, files: [file], source: "qq")
        try await first.manageQueue(.init(sessionID: first.id, action: .hold, messageID: id))
        let held = try #require(try await Self.snapshots(first).last?.messages.first)
        #expect(held.editing && held.source == "qq" && held.attachments.map(\.name) == ["notes.md"])
        release.continuation.yield()
        await first.waitForIdle()
        #expect(await first.canConfigureModel == false)
        await first.close()
        let recovered = try await home.session(id: first.id, provider: .registered(other.getModel()))
        var pending = held
        pending.editing = false
        let paused = AgentQueueSnapshot(messages: [pending], paused: true)
        #expect(try await Self.snapshots(recovered).last == paused)
        let appliedWhilePaused = try await recovered.configure(provider: .registered(initial.getModel()), thinking: .high, credentials: DeliveredCredentialSource())
        #expect(!appliedWhilePaused)
        let cursor = await recovered.log.lastSeq
        await recovered.close()
        let reopened = try await home.session(id: first.id, provider: .registered(other.getModel()))
        try await reopened.prompt("retry", messageID: id, files: [file])
        let replay = try await reopened.log.records(afterSeq: cursor).compactMap { record -> AgentQueueSnapshot? in
            guard case let .pendingQueue(snapshot) = record.event else { return nil }
            return snapshot
        }
        #expect(replay == [paused])
        #expect(try await Self.snapshots(reopened).last == paused)
        try await reopened.manageQueue(.init(sessionID: first.id, action: .hold, messageID: id))
        try await reopened.manageQueue(.init(sessionID: first.id, action: .edit, messageID: id, text: "after"))
        pending.text = "after"
        #expect(try await Self.snapshots(reopened).last == .init(messages: [pending], paused: true))
        #expect(seen.withValue { $0 }.isEmpty)
        try await reopened.manageQueue(.init(sessionID: first.id, action: .resume))
        await reopened.waitForIdle()
        let received = seen.withValue { $0 }
        #expect(received.contains("after") && received.contains("notes.md") && !received.contains("before\n\nAttached"))
        #expect(try home.read(held.attachments[0].path) == "test")
        let appliedAfterDrain = try await reopened.configure(provider: .registered(other.getModel()), thinking: .off, credentials: DeliveredCredentialSource())
        #expect(appliedAfterDrain)
        let repeated = try await reopened.configure(provider: .registered(other.getModel()), thinking: .off, credentials: DeliveredCredentialSource())
        #expect(repeated)
        let switches = try await reopened.log.records(afterSeq: cursor).compactMap { record -> String? in
            guard case let .modelChanged(_, model, _, _, _) = record.event else { return nil }
            return model
        }
        #expect(switches == [initial.getModel().id, other.getModel().id])
        #expect(try await reopened.log.readMetadata()?.modelID == other.getModel().id)
        let events = try await Self.turns(reopened)
        #expect(events == [.finished(reason: .completed), .userMessage(id: id, text: "after", attachments: held.attachments, source: "qq"), .finished(reason: .completed)])
        await reopened.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a modified attachment pauses before user delivery and can be retried after repair`() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let faux = await registerFauxProvider()
        defer { faux.unregister() }
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        faux.setResponses([
            .factory { _, _, _, _ in
                entered.continuation.yield()
                for await _ in release.stream { break }
                return fauxAssistantMessage("first")
            },
            .message(fauxAssistantMessage("second")),
        ])
        let session = try await home.session(provider: .registered(faux.getModel()))
        try await session.prompt("first")
        for await _ in entered.stream { break }
        let file = PromptFile(name: "file.txt", mimeType: "text/plain", data: Data("original".utf8))
        let id = UUID()
        try await session.prompt("second", messageID: id, files: [file])
        let item = try #require(try await Self.snapshots(session).last?.messages.first)
        let path = try #require(item.attachments.first?.path)
        try home.write(path, "modified")
        release.continuation.yield()
        await session.waitForIdle()
        let failed: [AgentSessionEvent] = [.finished(reason: .completed), .finished(reason: .failed)]
        #expect(try await Self.turns(session) == failed)
        #expect(try await Self.snapshots(session).last == .init(messages: [item], paused: true))
        try home.write(path, "original")
        try await session.manageQueue(.init(sessionID: session.id, action: .resume))
        await session.waitForIdle()
        let expected = failed + [.userMessage(id: id, text: "second", attachments: item.attachments), .finished(reason: .completed)]
        #expect(try await Self.turns(session) == expected)
        #expect(try await Self.snapshots(session).last == AgentQueueSnapshot())
        await session.close()
    }

    @Test
    func `an interrupted handoff restores only unacknowledged IDs and damage is never overwritten`() throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let directory = home.projectURL
        var queue = try PendingQueue(directory: directory, delivered: [])
        let selection = PendingQueue.Selection(provider: .githubCopilot(model: "saved"), thinking: "high", tier: "priority")
        let entries = ["delivered", "retry", "locked"].map {
            PendingQueue.Entry(id: UUID(), text: $0, files: [], selection: selection, runMode: .plan)
        }
        try queue.update {
            $0.messages = entries
            $0.messages[0].handoff = true
            $0.messages[1].handoff = true
            $0.messages[2].editing = true
        }
        var reopened = try PendingQueue(directory: directory, delivered: [entries[0].id])
        let recovered = AgentQueueSnapshot(messages: [entries[1].item, entries[2].item], paused: true)
        #expect(reopened.state.snapshot == recovered)
        #expect(reopened.state.messages.map(\.selection) == [selection, selection])
        #expect(try PendingQueue(directory: directory, delivered: []).state.snapshot == recovered)
        let file = directory.appendingPathComponent("pending.json")
        let damaged = Data("{bad".utf8)
        try damaged.write(to: file, options: .atomic)
        #expect(throws: SessionStoreError.self) { try reopened.update { $0.messages.removeAll() } }
        #expect(reopened.state.snapshot == recovered)
        #expect(throws: SessionStoreError.self) { _ = try PendingQueue(directory: directory, delivered: []) }
        #expect(try Data(contentsOf: file) == damaged)
    }
}
