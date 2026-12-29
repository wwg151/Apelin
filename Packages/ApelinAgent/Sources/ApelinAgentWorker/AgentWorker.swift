import ApelinCore
import ApelinProtocol
import Darwin
import Foundation
import KWWKAI

/// `apelin-agent`: one agent session per process, or the `credential-import` instance for accounts & skills.
public enum AgentWorker {
    public static let keychainAccessGroup = "wiki.qaq.apelin.agent"
    public static let defaultCopilotModel = "claude-sonnet-5.5"

    static let keychain = KeychainCredentialSource(accessGroup: keychainAccessGroup)
    static let accounts = AccountDesk(store: keychain)

    public static func main() -> Never {
        let state = WorkerState()
        WorkerMain.run(role: .agent, onCancel: { taskID, _ in
            Task {
                if await !accounts.cancel(taskID) {
                    await state.stop()
                }
            }
        }, onClose: {
            SessionJournal.interruptAll(reason: "the session host closed the worker's channel")
        }) { request, context in
            await handle(request, context: context, state: state)
        }
    }

    static func handle(_ request: ChannelRequest, context: WorkerContext, state: WorkerState) async -> (WireReply, [OwnedDescriptor]) {
        ModelCatalogIndex.use(root: context.dataFolder.root)
        return switch request.request.operation {
        case .agentOpen:
            await WorkerMain.serve(AgentOpenRequest.self, request) { open in
                guard let taskID = request.taskID else { throw ApelinError(.badRequest, "agentOpen comes with its task") }
                try await state.open(open, taskID: taskID, context: context)
                return AgentOpenResponse(sessionID: context.assignment.sessionID ?? "", task: TaskHandle(taskID: taskID, kind: .agent))
            }
        case .agentPrompt:
            await serveAcknowledged(AgentPromptRequest.self, request) { prompt in
                let session = try await state.session(prompt.sessionID)
                if let workflow = prompt.workflow {
                    guard prompt.fromSessionID == nil, prompt.source == nil else {
                        throw ApelinError(.badRequest, "Workflow requires local input / 协作仅接受本地输入")
                    }
                    let files = try promptFiles(prompt, descriptors: request.descriptors)
                    try await session.workflow(workflow, prompt: prompt, credentials: keychain, files: files)
                    return
                }
                try await session.beginOrdinarySend()
                defer { Task { await session.endOrdinarySend() } }
                if let defaults = prompt.modelDefaults {
                    await session.setModelDefaults(defaults)
                }
                if let asks = prompt.asksBeforeScreen {
                    await session.setAsksBeforeScreen(asks)
                }
                if let unlock = prompt.allowsUnlock {
                    await session.setAllowsUnlock(unlock)
                }
                // Each prompt carries the reader's injection as the app has
                // it now, so a chat that was already open hears the switch:
                // the worker says so in this message's `<system-state>`.
                if let injection = prompt.promptInjection {
                    await session.setPromptInjection(injection)
                }
                if let group = prompt.modelGroup, group.members.isEmpty {
                    throw ApelinError(.badRequest, "Empty model group / 模型组为空")
                }
                if let provider = prompt.modelGroup?.members.first?.provider ?? prompt.provider {
                    do {
                        let applied = try await session.configure(
                            provider: AgentWorker.provider(AgentOpenRequest(provider: provider, model: prompt.modelGroup?.members.first?.model ?? prompt.model)),
                            agentProvider: provider,
                            thinking: .init(rawValue: prompt.reasoningEffort?.rawValue ?? "off") ?? .off,
                            serviceTier: AgentWorker.serviceTier(prompt.serviceTier), modelLimits: prompt.modelLimits, credentials: keychain, modelGroup: prompt.modelGroup,
                        )
                        if !applied, prompt.fromSessionID != nil { throw AgentSession.busyModelSwitch }
                    } catch let error as ProviderResolutionError { throw AgentWorker.signInError(error) }
                }
                let files = try promptFiles(prompt, descriptors: request.descriptors)
                let sender: ConversationSender? = if let from = prompt.fromSessionID {
                    await AgentWorker.sender(from, context: context)
                } else {
                    nil
                }
                try await session.prompt(prompt.text, messageID: prompt.messageID, files: files, from: sender, source: prompt.source, runMode: prompt.runMode, request: prompt)
                await session.generateTitle(for: prompt.text)
            }
        case .agentQueue: await serveAcknowledged(AgentQueueRequest.self, request) { try await state.session($0.sessionID).manageQueue($0) }
        case .agentWithdraw: await serveAcknowledged(AgentWithdrawRequest.self, request) { try await state.session($0.sessionID).withdraw($0.messageID) }
        case .agentSteer: await serveAcknowledged(AgentSteerRequest.self, request) { try await state.session($0.sessionID).steer($0.text) }
        case .agentAbort: await serveAcknowledged(AgentAbortRequest.self, request) { try await state.stop($0.sessionID) }
        case .agentCompact:
            await serveAcknowledged(AgentCompactRequest.self, request) { compact in
                let session = try await state.session(compact.sessionID)
                await session.setModelDefaults(compact.modelDefaults)
                try await session.compact()
            }
        case .agentConfigure:
            await WorkerMain.serve(AgentConfigureRequest.self, request) { change in
                let session = try await state.session(change.sessionID)
                do {
                    let applied = try await session.configure(
                        provider: AgentWorker.provider(AgentOpenRequest(provider: change.modelGroup?.members.first?.provider ?? change.provider, model: change.modelGroup?.members.first?.model ?? change.model)),
                        agentProvider: change.modelGroup?.members.first?.provider ?? change.provider,
                        thinking: .init(rawValue: change.reasoningEffort?.rawValue ?? "off") ?? .off,
                        serviceTier: AgentWorker.serviceTier(change.serviceTier), modelLimits: change.modelLimits, credentials: AgentWorker.keychain, modelGroup: change.modelGroup,
                    )
                    guard applied else { return AgentConfigureResponse(applied: false) }
                } catch let error as ProviderResolutionError { throw AgentWorker.signInError(error) }
                return AgentConfigureResponse(applied: true)
            }
        case .agentApprove: await serveAcknowledged(AgentApproveRequest.self, request) { try await state.approve($0) }
        case .agentUpdatePolicy:
            await serveAcknowledged(AgentUpdatePolicyRequest.self, request) { update in
                let session = try await state.session(update.sessionID)
                if let mode = update.approvalMode {
                    await session.setApprovalMode(mode)
                }
                if let asks = update.asksBeforeScreen {
                    await session.setAsksBeforeScreen(asks)
                }
            }
        case .agentClose: await serveAcknowledged(AgentCloseRequest.self, request) { _ = try await state.session($0.sessionID); await state.close(.succeeded, message: "closed") }
        case .agentCredentialImport: await WorkerMain.serve(AgentCredentialImportRequest.self, request) { _ in await CredentialInbox(home: context.assignment.home).importAll(into: keychain) }
        case .agentAccountList: await WorkerMain.serve(AgentAccountListRequest.self, request) { _ in await accounts.list() }
        case .agentRewritePrompt:
            await WorkerMain.serve(AgentRewritePromptRequest.self, request) { req in
                try await PromptRewriter.rewrite(req, home: URL(fileURLWithPath: context.assignment.home, isDirectory: true), installRoot: context.assignment.installRoot, credentials: keychain)
            }
        case .agentSkillList:
            await WorkerMain.serve(AgentSkillListRequest.self, request) { req in
                SkillCatalog.listing(
                    userDirectory: ApelinDataRoot(home: URL(fileURLWithPath: context.assignment.home, isDirectory: true)).skills,
                    includeBodies: req.includeBodies ?? true,
                    includeDisabled: true,
                    named: req.name,
                )
            }
        case .agentAPIConfiguration: await WorkerMain.serve(AgentAPIConfigurationRequest.self, request) { try await accounts.apiConfiguration(for: $0.provider) }
        case .agentModelList: await WorkerMain.serve(AgentModelListRequest.self, request) { try await accounts.models(for: $0.provider, limitsFor: $0.limitsFor ?? [], detailsOnly: $0.detailsOnly == true) }
        case .agentModelActivate:
            await serveSignInTask(AgentModelActivateRequest.self, request, missing: "model verification requires a task") {
                try await accounts.activateModels($0, taskID: $1, reporter: SignInReporter(context: context))
            }
        case .agentSignIn:
            await serveSignInTask(AgentSignInRequest.self, request, missing: "agentSignIn comes with its task") {
                try await accounts.start($0, taskID: $1, reporter: SignInReporter(context: context))
            }
        case .agentSignInRespond: await serveAcknowledged(AgentSignInRespondRequest.self, request) { try await accounts.respond($0) }
        case .agentSignOut: await serveAcknowledged(AgentSignOutRequest.self, request) { try await accounts.signOut($0.provider) }
        default: WorkerMain.unimplemented(request)
        }
    }

    private static func serveAcknowledged<R: OperationRequest>(_ type: R.Type, _ request: ChannelRequest, _ body: (R) async throws -> Void) async -> (WireReply, [OwnedDescriptor]) where R.Response == Acknowledged {
        await WorkerMain.serve(type, request) { try await body($0); return Acknowledged() }
    }

    private static func serveSignInTask<R: OperationRequest>(_ type: R.Type, _ request: ChannelRequest, missing: String, _ body: (R, TaskID) async throws -> Void) async -> (WireReply, [OwnedDescriptor]) where R.Response == TaskHandle {
        await WorkerMain.serve(type, request) { req in
            guard let taskID = request.taskID else { throw ApelinError(.badRequest, missing) }
            try await body(req, taskID)
            return TaskHandle(taskID: taskID, kind: .signIn)
        }
    }

    static func promptFiles(_ prompt: AgentPromptRequest, descriptors: [OwnedDescriptor]) throws -> [PromptFile] {
        guard prompt.isWithinAttachmentLimits else { throw ApelinError(.badRequest, "invalid attachment descriptor") }
        let megabytes = prompt.attachmentLimitMB ?? AgentPromptRequest.defaultAttachmentMB
        var remaining = AgentPromptRequest.maximumMessageFileBytes
        return try (prompt.attachments ?? []).map { attachment in
            let isFrame = attachment.video?.time != nil
            let index = attachment.descriptor.index
            guard descriptors.indices.contains(index) else { throw ApelinError(.badRequest, "invalid attachment descriptor") }
            let descriptor = descriptors[index]
            let limit = isFrame ? AgentVideoPart.maximumFrameBytes : min(megabytes << 20, remaining)
            var info = stat()
            guard fstat(descriptor.rawValue, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_size <= off_t(limit) else {
                throw ApelinError(.badRequest, "attachments must be regular files no larger than \(limit >> 20) MB")
            }
            let handle = FileHandle(fileDescriptor: descriptor.rawValue, closeOnDealloc: false)
            try handle.seek(toOffset: 0)
            let size = Int(info.st_size)
            let data = try handle.read(upToCount: size + 1) ?? Data()
            guard data.count == size else { throw ApelinError(.badRequest, "attachment changed size while being read") }
            if !isFrame { remaining -= data.count }
            return PromptFile.received(attachment, data: data)
        }
    }

    static func sender(_ sessionID: String, context: WorkerContext) async -> ConversationSender {
        let listed = try? await context.host.agentList().sessions.first { $0.sessionID == sessionID }
        return ConversationSender(sessionID: sessionID, title: listed?.title)
    }

    static func serviceTier(_ wire: AgentServiceTier?) -> ServiceTier? {
        wire.flatMap { ServiceTier(rawValue: $0.rawValue) }
    }

    static func signInError(_ error: ProviderResolutionError, inboxRejected: [String] = []) -> ApelinError {
        switch error {
        case .missingCredentials:
            let suffix = inboxRejected.isEmpty ? "" : " (inbox: \(inboxRejected.joined(separator: "; ")))"
            return ApelinError(.denied, error.localizedDescription + suffix)
        case let .unresolved(message, reason):
            return reason.map { ApelinError(.unavailable, message, reason: $0) } ?? ApelinError(.internal, message)
        }
    }

    static func provider(_ open: AgentOpenRequest) throws -> ProviderConfiguration {
        // Workflow stages resolve their own frozen selection. Opening the log must not require sign-in.
        if open.workflowOnly == true, open.prompt == nil {
            return .registered(Model(id: "workflow-local", api: "workflow-local", provider: "workflow-local", baseURL: ""))
        }
        if let first = open.modelGroup?.members.first {
            return try self.provider(AgentOpenRequest(provider: first.provider, model: first.model))
        }
        let model = open.model.flatMap { $0.isEmpty ? nil : $0 }, provider = open.provider ?? .githubCopilot
        func requireModel() throws -> String {
            guard let model else { throw ApelinError(.badRequest, "name the model for \(provider.rawValue)") }
            return model
        }
        switch provider {
        case let .account(base, _):
            let selected: String?
            switch base {
            case .githubCopilot: selected = model ?? defaultCopilotModel
            case .anthropic, .anthropicOAuth, .openAICompatible: selected = try requireModel()
            case .account, .openAICompatibleEndpoint: throw ApelinError(.badRequest, "Invalid provider account.")
            default: selected = model
            }
            return .stored(storeID: provider.storeID, model: selected)
        case .githubCopilot: return .githubCopilot(model: model ?? defaultCopilotModel)
        case .anthropic: return try .anthropic(model: requireModel(), oauth: false)
        case .anthropicOAuth: return try .anthropic(model: requireModel(), oauth: true)
        case .openAICompatible: return try .openAICompatible(model: requireModel())
        case .openAICompatibleEndpoint: return try .stored(storeID: provider.storeID, model: requireModel())
        case .openAICodex, .cursor, .devin, .kiro, .qoder, .qoderCN, .workBuddy, .workBuddyAI,
             .trae, .traeIntl, .raccoon, .kimiCoding, .kimiCodingGlobal, .xai, .googleAIUltra, .zai, .zaiCodingCN,
             .openRouter, .openAI, .google, .deepSeek, .fireworksNexus, .openCodeGo, .openCodeZen:
            return .stored(storeID: provider.storeID, model: model)
        }
    }
}

actor WorkerState {
    let modelChoice = SessionModelChoice()
    private let stopPatience: Duration
    private let exitProcess: @Sendable () -> Void
    private var session: AgentSession?
    /// Guards against concurrent `open` calls writing the same event log before suspension completes.
    private var opening = false, closeWhenFinished = false, finished = false
    private var taskID: TaskID?, context: WorkerContext?, relay: Task<Void, Never>?

    init(stopPatience: Duration = .seconds(20), exitProcess: @escaping @Sendable () -> Void = { exit(0) }) {
        self.stopPatience = stopPatience; self.exitProcess = exitProcess
    }

    func open(_ open: AgentOpenRequest, taskID: TaskID, context: WorkerContext) async throws {
        guard session == nil, !opening else { throw ApelinError(.conflict, "this process already serves or is opening a session") }
        guard let sessionID = context.assignment.sessionID, SessionEventLog.isValidSessionID(sessionID) else { throw ApelinError(.badRequest, "an agent session needs a session id from the host") }
        guard let projectID = open.projectID, let projectName = open.projectName else { throw ApelinError(.badRequest, "the host did not name the session's project") }
        let identity: ApelinAgentWorker.ProjectIdentity
        do { identity = try ApelinAgentWorker.ProjectIdentity(id: projectID, name: ApelinAgentWorker.ProjectName(projectName)) }
        catch { throw ApelinError(.badRequest, "\(projectName) is not a project name") }

        let dataRoot = ApelinDataRoot(home: URL(fileURLWithPath: context.assignment.home, isDirectory: true))
        let projectURL = dataRoot.workspace(for: identity.name, temporaryID: open.temporaryID)
        opening = true; defer { opening = false }
        let imported = await CredentialInbox(home: context.assignment.home).importAll(into: AgentWorker.keychain)

        let session: AgentSession
        do {
            session = try await AgentSession(
                configuration: AgentSessionConfiguration(
                    id: sessionID, project: identity, temporaryID: open.temporaryID, provider: AgentWorker.provider(open),
                    agentProvider: open.workflowOnly == true ? nil : (open.modelGroup?.members.first?.provider ?? open.provider ?? .githubCopilot),
                    modelGroup: open.workflowOnly == true ? nil : open.modelGroup,
                    approval: ApprovalPolicy(mode: open.approvalMode, asksBeforeScreen: ScreenConsent.asks(open.asksBeforeScreen), allowsUnlock: ScreenConsent.allowsUnlock(open.allowsUnlock)),
                    dataRoot: dataRoot, thinking: .init(rawValue: open.reasoningEffort?.rawValue ?? "off") ?? .off,
                    serviceTier: AgentWorker.serviceTier(open.serviceTier), modelLimits: open.modelLimits,
                    modelDefaults: open.modelDefaults ?? .init(),
                    promptInjection: (open.promptInjection ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    installRoot: context.assignment.installRoot, hostRestarted: open.hostRestarted == true,
                    origin: open.origin,
                ),
                host: HostClient(service: context.host, sessionID: sessionID, project: identity, projectURL: projectURL, projectsURL: dataRoot.projects, modelChoice: modelChoice),
                credentials: AgentWorker.keychain,
            )
        } catch let error as ProviderResolutionError { throw AgentWorker.signInError(error, inboxRejected: imported.rejected) }
        catch let error as ApelinError { throw error }
        catch { throw ApelinError(.internal, error.localizedDescription) }

        await modelChoice.set(provider: open.modelGroup?.members.first?.provider ?? open.provider, model: open.modelGroup?.members.first?.model ?? open.model, reasoningEffort: open.reasoningEffort, serviceTier: open.serviceTier, modelLimits: open.modelLimits, modelGroup: open.modelGroup)
        try await serve(session, taskID: taskID, context: context, closeWhenFinished: open.closeWhenFinished == true)
        if let prompt = open.prompt, !prompt.isEmpty {
            try await session.prompt(prompt)
            if let title = open.title {
                await session.setTitle(title)
            } else if !closeWhenFinished {
                await session.generateTitle(for: prompt)
            }
        }
    }

    func serve(_ session: AgentSession, taskID: TaskID, context: WorkerContext, closeWhenFinished: Bool = false) async throws {
        self.session = session; self.taskID = taskID; self.context = context; self.closeWhenFinished = closeWhenFinished
        let boundary = try await session.replayBoundary()
        let events = try await session.events(afterSeq: 0), relay = EventRelay(context: context, taskID: taskID)
        self.relay = Task { [weak self] in
            for await record in events {
                await relay.relay(record.event, recordedAt: record.date, historical: record.seq <= boundary)
                if record.seq > boundary, case let .finished(reason) = record.event {
                    await relay.flush(); await self?.runFinished(reason)
                }
            }
            await relay.flush()
        }
    }

    func session(_ id: String) throws -> AgentSession {
        guard let session, id == session.id else { throw ApelinError(.notFound, "this process does not serve session \(id)") }
        return session
    }

    func approve(_ approve: AgentApproveRequest) async throws {
        let session = try session(approve.sessionID)
        guard await session.pendingApprovals.contains(where: { $0.id == approve.approvalID }) else { throw ApelinError(.notFound, "This approval request is no longer waiting for a decision.") }
        try await session.approve(requestID: approve.approvalID, decision: Self.decision(approve), answer: approve.answer)
    }

    static func decision(_ approve: AgentApproveRequest) -> ApelinAgentWorker.ApprovalDecision {
        approve.decision == .approve ? .approve(approve.scope == .session ? .session : .once) : .deny(reason: "denied in Apelin")
    }

    func stop(_ sessionID: String) async throws {
        _ = try session(sessionID); await stop()
    }

    /// Aborts the run and ends the task if it ignores cancellation past `stopPatience` (#59, #67).
    func stop() async {
        guard let session else { return }
        let stopped = await session.abort(), patience = stopPatience
        Task { [weak self] in
            do { try await Task.sleep(for: patience) } catch { return }
            if !stopped.hasEnded {
                await self?.endUnstopped()
            }
        }
    }

    private func endUnstopped() {
        guard !finished else { return }
        finished = true
        if let context, let taskID {
            let message = "This chat did not stop in time, so Apelin ended it. Send a message to continue."
            context.emit(taskID, "error", .object(["message": .string(message), "reason": .string(ApelinError.Reason.unstopped.rawValue)]))
            context.finish(taskID, .cancelled, message: message)
        }
        let exitProcess = exitProcess
        // sleep-cancellation: detached process-exit drain delay before exitProcess()
        Task.detached { try? await Task.sleep(nanoseconds: 500_000_000); exitProcess() }
    }

    private func runFinished(_ reason: FinishReason) async {
        guard closeWhenFinished else { return }
        let state: TaskState = switch reason { case .completed: .succeeded; case .aborted: .cancelled; case .failed: .failed }
        await close(state, message: "the run \(reason.rawValue)")
    }

    func close(_ state: TaskState, message: String) async {
        guard !finished else { return }
        finished = true
        let session = session, context = context, taskID = taskID, exitProcess = exitProcess
        Task.detached {
            await session?.close()
            if let context, let taskID {
                context.finish(taskID, state, message: message)
            }
            // sleep-cancellation: detached process-exit drain delay before exitProcess()
            try? await Task.sleep(nanoseconds: 500_000_000)
            exitProcess()
        }
    }
}

actor EventRelay {
    private let emit: @Sendable (String, ApelinCore.JSONValue?) -> Void
    private var waiting = 0
    /// True while the records being relayed were read back from the log
    /// before this worker opened, not produced by its current turn.
    private var historical = false

    init(context: WorkerContext, taskID: TaskID) {
        self.init { context.emit(taskID, $0, $1) }
    }

    init(emit: @escaping @Sendable (String, ApelinCore.JSONValue?) -> Void) {
        self.emit = emit
    }

    func relay(_ event: AgentSessionEvent, recordedAt: Date? = nil, historical: Bool = false) {
        // Opening a new worker already supplied its current choice. A prior
        // worker's switches must not overwrite it in the host, app or tools.
        if historical, case .modelChanged = event { return }
        self.historical = historical
        for (kind, payload) in Self.events(for: event, waiting: &waiting, recordedAt: recordedAt) {
            emitEvent(kind, payload)
        }
    }

    /// A replay's payload is the record's own, with `historical` beside it
    /// so the app and the chat channels know none of it is happening now.
    private func emitEvent(_ kind: String, _ payload: ApelinCore.JSONValue?) {
        guard historical else {
            emit(kind, payload)
            return
        }
        var values: [String: ApelinCore.JSONValue] = [:]
        if let payload, case let .object(held) = payload {
            values = held
        }
        values["historical"] = .bool(true)
        emit(kind, .object(values))
    }

    func flush() {}

    static func events(for event: AgentSessionEvent, waiting: inout Int, recordedAt: Date? = nil) -> [(String, ApelinCore.JSONValue?)] {
        func messageEvent(_ kind: String, _ id: UUID, _ text: String, _ attachments: some Encodable, _ source: String?) -> [(String, ApelinCore.JSONValue?)] {
            [(
                kind,
                object(
                    ("id", .string(id.uuidString)), ("text", .string(text)),
                    ("attachments", encode(attachments, fallback: .array([]))),
                    ("source", source.map(ApelinCore.JSONValue.string)),
                )
            )]
        }
        switch event {
        case let .userMessage(id, text, attachments, source): return messageEvent("prompt", id, text, attachments, source)
        case let .userMessageQueued(id, text, attachments, source): return messageEvent("queued", id, text, attachments, source)
        case let .pendingQueue(snapshot): return [("pendingQueue", encode(snapshot))]
        case let .queuedMessagesDropped(ids): return [("queueDropped", .object(["ids": .array(ids.map { .string($0.uuidString) })]))]
        case let .promptSubmitted(text, from): return [("prompt", object(("text", .string(text)), ("from", from.map(ApelinCore.JSONValue.string))))]
        case let .titleUpdated(text): return [("title", .object(["text": .string(text)]))]
        case let .modelChanged(provider, model, reasoningEffort, serviceTier, modelGroupID):
            return [(
                "model",
                object(
                    ("provider", provider.map { .string($0.rawValue) }),
                    ("model", .string(model)),
                    ("reasoningEffort", reasoningEffort.map { .string($0.rawValue) }),
                    ("serviceTier", serviceTier.map { .string($0.rawValue) }),
                    ("modelGroupID", modelGroupID.map { .string($0) }),
                ),
            )]
        case let .projectNameSuggested(name): return [("projectNameSuggested", .object(["name": .string(name)]))]
        case let .workflowStatus(value): return [("workflowStatus", .object(["value": .string(value)]))]
        case let .steered(text): return [("steer", .object(["text": .string(text)]))]
        case .messageStarted: return [("messageStarted", nil)]
        case .messageDiscarded: return [("messageDiscarded", nil)]
        case .reconnecting: return [("reconnecting", nil)]
        case .waitingForNetwork: return [("waitingForNetwork", nil)]
        case .toolCallPreparing: return [("toolCallPreparing", nil)]
        case let .textDelta(text): return [("text", .object(["text": .string(text)]))]
        case let .thinkingDelta(text): return [("thinking", .object(["text": .string(text)]))]
        case let .messageFinished(text): return [("message", .object(["text": .string(text)]))]
        case let .received(tokens, sample):
            // Old records only have the event timestamp. New ones preserve
            // the last streamed delta separately from the billed total.
            let seconds = sample?.seconds ?? recordedAt?.timeIntervalSince1970
            return [("received", object(
                ("tokens", .number(Double(tokens))),
                ("sampleTokens", sample.map { .number(Double($0.tokens)) }),
                ("sampledAt", seconds.map { .number($0) }),
            ))]
        case let .replyUsage(input, output, read, write):
            return [("replyUsage", .object([
                "input": .number(Double(input)), "output": .number(Double(output)),
                "read": .number(Double(read)), "write": .number(Double(write)),
            ]))]
        case let .contextUsage(tokens, window):
            return [("contextUsage", .object(["tokens": .number(Double(tokens)), "window": .number(Double(window))]))]
        case let .toolCallStarted(call):
            return [("toolCall", .object(["id": .string(call.id), "tool": .string(call.name), "arguments": .string(ToolArgumentRedaction.redacted(call.arguments, tool: call.name))]))]
        case let .toolCallFinished(result):
            return [("toolResult", .object(["id": .string(result.id), "tool": .string(result.name), "output": .string(result.output), "isError": .bool(result.isError), "attachments": encode(result.attachments ?? [], fallback: .array([]))]))]
        case let .approvalRequested(request):
            waiting += 1
            return [("approvalRequested", approvalPayload(request)), (TaskEvent.stateKind, .object(["state": .string(TaskState.waitingForApproval.rawValue)]))]
        case let .approvalResolved(requestID, decision):
            waiting = max(0, waiting - 1)
            var resolved: [(String, ApelinCore.JSONValue?)] = [("approvalResolved", .object(["approvalID": .string(requestID), "decision": .string(decisionName(decision))]))]
            if waiting == 0 {
                resolved.append((TaskEvent.stateKind, .object(["state": .string(TaskState.running.rawValue)])))
            }
            return resolved
        case let .notice(title, body): return [(AgentNoticeRules.eventKind, object(("body", .string(body)), ("title", title.map(ApelinCore.JSONValue.string))))]
        case let .error(message, reason): return [("error", object(("message", .string(message)), ("reason", reason.map { .string($0.rawValue) })))]
        case let .finished(reason): return [("finished", .object(["reason": .string(reason.rawValue)]))]
        case .compactionStarted: return [("compactionStarted", nil)]
        case let .compactionFinished(result): return [("compactionFinished", encode(result))]
        }
    }

    private static func encode(_ value: some Encodable, fallback: ApelinCore.JSONValue = .null) -> ApelinCore.JSONValue {
        (try? ApelinCore.JSONValue(encoding: value)) ?? fallback
    }

    private static func object(_ pairs: (String, ApelinCore.JSONValue?)...) -> ApelinCore.JSONValue {
        .object(pairs.reduce(into: [:]) {
            if let value = $1.1 {
                $0[$1.0] = value
            }
        })
    }

    static func approvalPayload(_ request: ApprovalRequest) -> ApelinCore.JSONValue {
        object(
            ("approvalID", .string(request.id)), ("toolCallID", .string(request.toolCallID)), ("tool", .string(request.tool)),
            ("arguments", .string(ToolArgumentRedaction.redacted(request.arguments, tool: request.tool))),
            ("workingDirectory", .string(request.workingDirectory)), ("projectID", .string(request.projectID)),
            ("fingerprint", .string(request.fingerprint)), ("reason", .string(request.reason)),
            ("allowsSessionScope", .bool(request.allowsSessionScope)), ("detail", detailJSON(request.detail)),
        )
    }

    private static func detailJSON(_ detail: ApprovalDetail) -> ApelinCore.JSONValue? {
        func tagged(_ key: String, _ value: some Encodable) -> ApelinCore.JSONValue {
            .object([key: encode(value)])
        }
        switch detail {
        case let .question(value): return tagged(AgentQuestionRules.detailKey, value)
        case .none: return nil
        case let .descriptionChanged(kind, digest, diff): return .object(["descriptionChanged": .object(["kind": .string(kind.rawValue), "digest": .string(digest), "diff": .string(diff)])])
        case let .command(v): return tagged("command", v)
        case let .rootCommand(v): return tagged(RunCodeApproval.rootCommandDetail, v)
        case let .packageRemoval(id): return .object(["packageRemoval": .object(["installationID": .string(id)])])
        case let .gitPush(remote, branch): return .object(["gitPush": object(("remote", .string(remote)), ("branch", branch.map(ApelinCore.JSONValue.string)))])
        case let .forcePush(v): return tagged("forcePush", v)
        case let .squash(v): return tagged("squash", v)
        case let .gitSettings(summary): return .object(["gitSettings": .object(["summary": .string(summary)])])
        case let .toolchainSetup(v): return tagged("toolchainSetup", v)
        case let .sdkImport(v): return tagged("sdkImport", v)
        case let .otherProject(v): return tagged("otherProject", v)
        case let .externalBuild(v): return tagged("externalBuild", v)
        case let .skillChange(v): return tagged("skillChange", v)
        case let .projectRename(v): return tagged("projectRename", v)
        case let .feedback(v): return tagged("feedback", v)
        case let .feedbackEdit(v): return tagged("feedbackEdit", v)
        case let .repositoryCreate(v): return tagged("repositoryCreate", v)
        case let .repositoryFork(v): return tagged("repositoryFork", v)
        case let .issueCreate(v): return tagged("issueCreate", v)
        case let .issueComment(v): return tagged("issueComment", v)
        case let .workflowDispatch(v): return tagged("workflowDispatch", v)
        case let .projectDelete(v): return tagged("projectDelete", v)
        case let .packagePublish(v): return tagged("packagePublish", v)
        case let .packageRelease(v): return tagged("packageRelease", v)
        case let .screenControl(use): return .object(screenDetail(use))
        case let .resetToRemote(v): return tagged("resetToRemote", v)
        }
    }

    static func screenDetail(_ use: ScreenControlApproval) -> [String: ApelinCore.JSONValue] {
        func marker(_ operation: AppOperation, request: ApelinCore.JSONValue? = nil) -> ApelinCore.JSONValue {
            object(("operation", .string(operation.rawValue)), ("request", request))
        }
        switch use {
        case let .readTree(targetID):
            return [ScreenConsent.detailKey: marker(.readUITree, request: try? ApelinCore.JSONValue(encoding: ApelinProtocol.ReadUITreeRequest(targetID: targetID)))]
        case let .interact(targetID, action):
            let request = (try? HostClient.action(action)).flatMap { try? ApelinCore.JSONValue(encoding: ApelinProtocol.UIActionRequest(targetID: targetID, action: $0)) }
            return [ScreenConsent.detailKey: marker(.uiAction, request: request)]
        case let .command(invocation, asRoot):
            return [ScreenConsent.detailKey: marker(.agentRunCode), asRoot ? RunCodeApproval.rootCommandDetail : "command": encode(invocation)]
        }
    }

    static func decisionName(_ decision: ApelinAgentWorker.ApprovalDecision) -> String {
        switch decision { case .approve: "approve"; case .deny: "deny" }
    }
}
