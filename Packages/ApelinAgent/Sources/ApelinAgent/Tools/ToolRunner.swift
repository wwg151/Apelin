import struct ApelinCore.MemorySnapshot
import struct ApelinCore.MemoryStore
import struct ApelinCore.TodoStore
import enum ApelinCore.TodoStoreError
import enum ApelinProtocol.AgentRunMode
import enum ApelinCore.MemoryStoreError
import enum ApelinProtocol.AgentToolName
import struct ApelinProtocol.ApelinError
import enum ApelinProtocol.BuildBootstrap
import enum ApelinProtocol.BuildConfiguration
import struct ApelinProtocol.GitPushLease
import Foundation
import KWWKAgent
import KWWKAI

struct ToolDeniedError: Error, LocalizedError {
    var message: String
    var errorDescription: String? {
        message
    }
}

struct ToolStoppedError: Error, LocalizedError {
    var errorDescription: String? {
        "Stopped by the user before this call answered. If it started work on the device, that work may still finish: check its state before starting it again."
    }
}

/// Gathers call facts, enforces the approval gate, and executes file tools locally or host tools over RPC.
actor ToolRunner {
    let sessionID: String
    let project: ProjectIdentity
    let root: ScopedRoot
    private var policy: ApprovalPolicy
    let host: HostClient
    let digests: any ApprovalDigestStore
    let gate: ApprovalGate
    let memory: MemoryStore?
    let todos: TodoStore?
    let skills: URL?
    let readOnlyRoots: ReadOnlyRoots
    let record: (@Sendable (AgentSessionEvent) async throws -> Void)?
    let webFetch: WebFetch
    let toolExtensions: ToolExtensionSessions
    let journal: SessionJournal?
    private var notices = UserNotices()
    private var compaction: (@Sendable () async throws -> String)?
    private var planMode = false
    private var workflowStage: String?
    private var workflowEpoch: UInt64 = 0
    private var workflowRecords: [String] = []
    private var buildSources: [String: String] = [:]
    private var packageSources: [String: (digest: String, version: String)] = [:]

    private var workflowIDs: Set<String>?

    func setWorkflowStage(_ stage: String?, ids: Set<String>? = nil) {
        workflowIDs = ids
        workflowEpoch &+= 1
        workflowStage = stage
        workflowRecords.removeAll()
        buildSources.removeAll()
        packageSources.removeAll()
    }

    func workflowBuildStatus() -> String? {
        workflowRecords.isEmpty ? nil : workflowRecords.joined(separator: "\n")
    }

    private static func evidenceField(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? "unknown"
    }

    private func recordEvidence(_ line: String, source: String?, epoch: UInt64) {
        guard workflowStage == "implementation", workflowEpoch == epoch else { return }
        workflowRecords.append("\(line) source=\(source ?? "unbound")")
    }

    private func checkWorkflow(_ tool: InvocationFacts.Tool, arguments: JSONValue) throws {
        guard let stage = workflowStage else { return }
        switch stage {
        case "design":
            if case let .local(name) = tool, [.fileRead, .fileList, .fileFind, .fileGrep].contains(name) {
                let path = arguments.argString("path") ?? "."
                if !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), readOnlyRoots.root(containing: path) == nil { return }
            }
        case "implementation":
            let key: String = switch tool {
            case let .local(name): name.rawValue
            case let .toolExtension(ext): ext.name
            }
            if !key.hasPrefix("apelin_conversation_"), key != "apelin_run_mode" { return }
        default: break // Review and unknown stages fail closed.
        }
        throw ToolDeniedError(message: "This tool or path is unavailable during workflow stage \(stage).")
    }

    private func requireWorkflowEpoch(_ epoch: UInt64) throws {
        guard workflowEpoch == epoch else { throw ToolDeniedError(message: "The workflow stage changed before execution.") }
    }

    static let maxImageBytes = 4 * 1024 * 1024
    static let stopGrace: Duration = .seconds(2)

    init(
        sessionID: String, project: ProjectIdentity, root: ScopedRoot, policy: ApprovalPolicy,
        host: HostClient, digests: any ApprovalDigestStore, gate: ApprovalGate,
        memory: MemoryStore? = nil, todos: TodoStore? = nil, skills: URL? = nil, readOnlyRoots: ReadOnlyRoots = .none,
        record: (@Sendable (AgentSessionEvent) async throws -> Void)? = nil,
        webFetch: WebFetch = .shared, journal: SessionJournal? = nil,
    ) {
        self.sessionID = sessionID; self.project = project; self.root = root; self.policy = policy
        self.host = host; self.digests = digests; self.gate = gate; self.memory = memory; self.todos = todos
        self.skills = skills; self.readOnlyRoots = readOnlyRoots; self.record = record
        self.webFetch = webFetch; self.journal = journal; toolExtensions = ToolExtensionSessions(host: host)
    }

    @discardableResult
    func setMode(_ mode: ApprovalMode) -> Bool {
        guard policy.mode != mode else { return false }
        policy.mode = mode; return true
    }

    var approvalMode: ApprovalMode {
        policy.mode
    }

    var asksBeforeScreen: Bool {
        policy.asksBeforeScreen
    }

    func setRunMode(_ mode: AgentRunMode) {
        guard workflowStage == nil else { return }
        planMode = mode == .plan
    }

    var isPlanRun: Bool {
        planMode
    }

    func setAsksBeforeScreen(_ asks: Bool) {
        policy.asksBeforeScreen = asks
    }

    /// Let the Agent Unlock the Device (`ScreenConsent`), as the app has it.
    func setAllowsUnlock(_ allows: Bool) {
        policy.allowsUnlock = allows
    }

    var allowsUnlock: Bool {
        policy.allowsUnlock
    }

    func turnEnded() {
        notices.turnEnded()
    }

    func setCompaction(_ handler: @escaping @Sendable () async throws -> String) {
        compaction = handler
    }

    func closeToolExtensions() async {
        await toolExtensions.closeAll()
    }

    nonisolated func agentTools(extensions: [OfferedToolExtension] = []) -> [AgentTool] {
        let local = AgentToolName.allCases.filter { !project.isTemporary || !$0.isProjectOnly }.map { name in
            AgentTool(name: name.rawValue, label: name.rawValue, description: name.summary, parameters: ToolReason.adding(to: name.parameters)) { id, args, cancel, _ in
                try await self.run(.local(name), toolCallID: id, arguments: ToolReason.removing(from: args), cancellation: cancel)
            }
        }
        let external = extensions.flatMap(\.definitions).map { def -> AgentTool in
            let ext = def.tool
            var tool = AgentTool(name: ext.name, label: ext.name, description: def.description, parameters: def.parameters) { id, args, cancel, _ in
                try await self.run(.toolExtension(ext), toolCallID: id, arguments: ToolReason.removing(from: args), cancellation: cancel)
            }
            tool.omitsBlankOptionalArguments = true
            return tool
        }
        return local + external
    }

    // MARK: - Gate

    /// Runs off the actor so a Stop ends any blocked call within `stopGrace` (#59).
    nonisolated func run(_ tool: InvocationFacts.Tool, toolCallID: String, arguments: JSONValue, cancellation: CancellationHandle? = nil) async throws -> AgentToolResult {
        do {
            return try await Self.untilCancelled(cancellation) {
                try await self.gated(tool, toolCallID: toolCallID, arguments: arguments, cancellation: cancellation)
            }
        } catch {
            let stopped = cancellation?.isCancelled == true || Task.isCancelled
            journal?.note(ToolCallOutcome.of(error, stopped: stopped), for: toolCallID)
            if stopped, error is CancellationError {
                throw ToolStoppedError()
            }
            throw error
        }
    }

    private func gated(_ tool: InvocationFacts.Tool, toolCallID: String, arguments: JSONValue, cancellation: CancellationHandle?) async throws -> AgentToolResult {
        let arguments = switch tool {
        case let .local(name): ToolArguments.normalized(arguments, for: name)
        case let .toolExtension(t): ToolArguments.normalized(arguments, keeping: t.required)
        }
        let epoch = workflowEpoch
        try checkWorkflow(tool, arguments: arguments)
        if case .local(.projectBuild) = tool, ProjectBuildSystem.read(in: root) == .external, ProjectBuildSystem.externalScript(in: root) == nil {
            throw ToolDeniedError(message: ProjectBuildSystem.externalBuildRefusal)
        }
        if planMode, let refusal = planRefusal(tool, arguments: arguments) {
            journal?.note(ToolCallOutcome(.denied, "a plan run refused it"), for: toolCallID)
            throw ToolDeniedError(message: refusal)
        }
        let facts = try await gatherFacts(tool, arguments: arguments)
        let workingDirectory = arguments.argString("cwd") ?? "."
        let (toolName, bound): (String, String?) = switch tool {
        case let .local(name): (name.rawValue, facts.description?.digest)
        case let .toolExtension(t): (t.name, "\(t.extensionID) \(t.extensionVersion)")
        }
        let fingerprint = ApprovalFingerprint.make(tool: toolName, arguments: arguments, workingDirectory: workingDirectory, projectID: project.id, digest: bound)
        let ask: (String, ApprovalDetail) async throws -> ApprovalEvidence = { reason, detail in
            try await self.askUser(tool, toolName: toolName, toolCallID: toolCallID, arguments: arguments, workingDirectory: workingDirectory, fingerprint: fingerprint, reason: reason, detail: detail, cancellation: cancellation)
        }
        let evidence: ApprovalEvidence
        switch policy.evaluate(facts, root: root) {
        case let .allow(allowed): evidence = allowed
        case let .deny(reason):
            journal?.note(ToolCallOutcome(.denied, "the approval policy refused it: \(reason)"), for: toolCallID)
            throw ToolDeniedError(message: "refused: \(reason)\(readOnlyNote(tool))")
        case let .ask(reason, detail): evidence = try await ask(reason, detail)
        }
        try cancellation?.throwIfCancelled()
        try requireWorkflowEpoch(epoch)

        switch tool {
        case let .toolExtension(t):
            return try await runExtension(t, arguments: arguments, cancellation: cancellation)
        case let .local(name):
            do { return try await execute(name, toolCallID: toolCallID, arguments: arguments, facts: facts, approval: evidence, cancellation: cancellation) }
            catch let refusal as HostRefusedPresetError {
                guard case .preset = evidence, let command = facts.command else { throw refusal }
                let approved = try await ask("Apelin could not confirm that this command is one of your approved presets. Review it before running.", .command(command))
                try cancellation?.throwIfCancelled()
                try requireWorkflowEpoch(epoch)
                return try await execute(name, toolCallID: toolCallID, arguments: arguments, facts: facts, approval: approved, cancellation: cancellation)
            }
        }
    }

    private func askUser(
        _ tool: InvocationFacts.Tool, toolName: String, toolCallID: String, arguments: JSONValue,
        workingDirectory: String, fingerprint: String, reason: String, detail: ApprovalDetail, cancellation: CancellationHandle?,
    ) async throws -> ApprovalEvidence {
        let sessionScope = Self.allowsSessionScope(tool, detail: detail)
        if sessionScope, await gate.isRemembered(fingerprint) {
            return .user(requestID: ApprovalEvidence.sessionRequestID, fingerprint: fingerprint)
        }
        let request = ApprovalRequest(
            id: UUID().uuidString, toolCallID: toolCallID, tool: toolName, arguments: arguments.canonicalJSON,
            workingDirectory: workingDirectory, projectID: project.id, fingerprint: fingerprint,
            reason: reason, detail: detail, allowsSessionScope: sessionScope,
        )
        switch await gate.request(request, cancellation: cancellation) {
        case .approve: return .user(requestID: request.id, fingerprint: fingerprint)
        case let .deny(reason):
            if cancellation?.isCancelled != true, !Task.isCancelled {
                journal?.note(ToolCallOutcome(.denied, "the user declined it"), for: toolCallID)
            }
            throw ToolDeniedError(message: "the user declined this call\(reason.map { ": \($0)" } ?? "")")
        }
    }

    static func allowsSessionScope(_ tool: InvocationFacts.Tool, detail: ApprovalDetail) -> Bool {
        switch detail {
        case .none, .command:
            guard case let .local(name) = tool else { return true }
            return ![
                .packageRemove, .gitPush, .toolchainSetup, .sdkImport, .skillSave, .skillRemove,
                .feedbackSend, .gitCreateRepository, .gitForkRepository, .projectDelete, .packagePublish,
                .packageRelease, .feedbackEdit, .gitCreateIssue, .gitCommentIssue, .gitRunWorkflow,
                .gitSquash, .gitResetToRemote,
            ].contains(name)
        default: return false
        }
    }

    // MARK: - Execution

    private func execute(
        _ name: AgentToolName, toolCallID: String, arguments: JSONValue,
        facts: InvocationFacts, approval: ApprovalEvidence, cancellation: CancellationHandle?,
    ) async throws -> AgentToolResult {
        let files = ProjectFileTools(root: root)
        switch name {
        case .memoryList, .memorySave, .memoryDelete: return try executeMemory(name, arguments: arguments)
        case .todoList, .todoWrite: return try executeTodos(name, arguments: arguments)
        case .skillRead:
            guard let skills else { throw ToolDeniedError(message: "Skills are unavailable.") }
            return try text(SkillReader(userDirectory: skills).read(arguments))
        case .skillList: return try json(skillTools().list(arguments))
        case .skillSave, .skillRemove:
            guard case let .skillChange(change) = facts.detail else { throw ToolDeniedError(message: "the skill to change could not be identified") }
            let tools = try skillTools()
            return name == .skillSave ? try json(tools.save(change)) : try json(tools.remove(change))
        case .questionAsk:
            return try await askQuestion(arguments, toolCallID: toolCallID, cancellation: cancellation)
        case .notificationSend:
            guard let record else { throw ToolDeniedError(message: "Notifications are unavailable.") }
            let notice = try notices.take(arguments, now: Date())
            try await record(.notice(title: notice.title, body: notice.body))
            return text(notices.sentMessage)
        case .conversationCompact:
            guard let compaction else { throw ToolDeniedError(message: "Compaction is unavailable.") }
            return try await text(compaction())
        case .webFetch:
            let webFetch = webFetch
            return try await text(Self.untilCancelled(cancellation) { try await webFetch.fetch(arguments) }.answer)
        case .fileWrite: return try text(files.writeFile(arguments))
        case .fileEdit: return try text(files.patchFile(arguments))
        case .fileCreate: return try text(files.createFile(arguments))
        case .fileRead:
            let reader = readFiles(arguments)
            if let excerpt = try reader.readExcerpt(arguments) { return try text(excerpt) }
            if let image = try reader.readImage(arguments) {
                return AgentToolResult(content: [.text(TextContent(text: image.summary)), .image(ImageContent(data: image.data.base64EncodedString(), mimeType: image.mimeType))])
            }
            return try text(reader.readFile(arguments))
        case .fileList: return try text(readFiles(arguments).list(arguments))
        case .fileGrep: return try text(readFiles(arguments).grep(arguments))
        case .fileFind: return try text(readFiles(arguments).find(arguments))
        case .fileShow: return try files.show(arguments)
        case .fileExtract:
            let (path, destination) = try files.archiveToExtract(arguments)
            let result = try await host.extractArchive(path: path, destination: destination)
            return try text(files.extracted(result, path: path, destination: destination))
        case .projectCheckDistribution: return try await json(host.checkDistribution(bootstrap: Self.bootstrap(arguments)))
        case .templateList: return try await json(host.projectTemplates())
        case .projectList: return try json(host.projects())
        case .projectRename:
            guard let target = facts.targetProject else { throw ToolDeniedError(message: "the project to rename could not be identified") }
            let automatic = arguments.argBool("automatic") ?? false
            var renamed = try await host.renameProject(projectID: target.id, folder: target.name.rawValue, displayName: arguments.requireString("display_name").trimmingCharacters(in: .whitespaces), automatic: automatic)
            if automatic, target.id == project.id {
                renamed.identifierHint = PlaceholderIdentifiers.renameHint(in: root)
            }
            return json(renamed)
        case .projectDelete:
            guard case let .projectDelete(d) = facts.detail else { throw ToolDeniedError(message: "the project to delete could not be identified") }
            return try await json(host.deleteProject(projectID: d.projectID, folder: d.folder))
        case .projectCreate:
            return try await json(host.createProject(templateID: arguments.requireString("template"), name: arguments.requireString("name"), values: Self.templateValues(arguments)))
        case .sdkAnalyzeFramework, .sdkReadHeader:
            let sdk = try await host.registeredSDK(sdkID: arguments.argString("sdk_id"))
            let tools = try FrameworkTools(sdk: ScopedRoot(URL(fileURLWithPath: sdk.rootPath, isDirectory: true)))
            let output = name == .sdkAnalyzeFramework ? try tools.analyze(arguments) : try tools.header(arguments)
            return text("SDK \(sdk.sdkID) (\(sdk.platform) \(sdk.version))\n\(output)")
        case .shellRun:
            guard let invocation = facts.command else { throw ToolArgumentError("shell_run needs argv, command or script") }
            let timeout = min(1800, max(1, arguments.argInt("timeout_seconds") ?? 120))
            let ran = try await host.runCode(invocation, workingDirectory: facts.workingDirectory, timeoutSeconds: timeout, asRoot: facts.runsAsRoot, approval: approval)
            if ran.timedOut == true {
                journal?.note(ToolCallOutcome(.timedOut, "killed after \(timeout) s"), for: toolCallID)
            }
            return json(ran)
        case .projectBuild:
            let isExternal = if case .externalBuild = facts.detail {
                true
            } else {
                false
            }
            guard isExternal || facts.description != nil else { throw ToolDeniedError(message: "the build description could not be checked") }
            let configuration = BuildConfiguration(rawValue: arguments.argString("configuration") ?? "debug") ?? .debug
            let epoch = workflowEpoch
            let source = URL(fileURLWithPath: root.path)
            let before = workflowStage == "implementation" ? try? WorkflowSnapshot.capture(root: source).version : nil
            let target = Self.evidenceField(arguments.argString("bootstrap") ?? "device")
            let options = "bootstrap=\(target) configuration=\(configuration.rawValue)"
            var built: BuildResponse
            do {
                built = try await host.build(configuration: configuration, bootstrap: Self.bootstrap(arguments))
            } catch {
                if workflowStage == "implementation", workflowEpoch == epoch {
                    let after = try? WorkflowSnapshot.capture(root: source).version
                    let reason = Self.evidenceField(String(describing: type(of: error)))
                    recordEvidence("build_id=unknown result=error \(options) arch=unknown error=\(reason)", source: before == after ? before : nil, epoch: epoch)
                }
                throw error
            }
            if workflowStage == "implementation", workflowEpoch == epoch {
                let result = built.succeeded ? "succeeded" : "failed"
                let after = try? WorkflowSnapshot.capture(root: source).version
                let version = before == after ? before : nil
                let packages = built.artifacts.filter { $0.kind == .package }
                let architectures = packages.compactMap { package -> String? in
                    guard package.name.hasSuffix(".deb"), let suffix = package.name.dropLast(4).split(separator: "_").last,
                          ["iphoneos-arm64e", "iphoneos-arm64", "iphoneos-arm", "all"].contains(String(suffix)) else { return nil }
                    return String(suffix)
                }
                let arch = architectures.isEmpty ? "unknown" : architectures.joined(separator: ",")
                recordEvidence("build_id=\(Self.evidenceField(built.buildID)) result=\(result) \(options) arch=\(arch)", source: version, epoch: epoch)
                if built.succeeded, let version {
                    buildSources[built.buildID] = version
                    for package in packages { packageSources[package.id] = (package.digest, version) }
                }
            }
            if built.succeeded, configuration == .debug, !isExternal {
                built.identifierHint = await firstInstallIdentifierHint()
            }
            return json(built)
        case .packageInstall:
            guard facts.description != nil else { throw ToolDeniedError(message: "the packaging description could not be checked") }
            let epoch = workflowEpoch
            let artifactID = try arguments.requireString("artifact_id")
            let digest = try arguments.requireString("artifact_digest")
            let package = packageSources[artifactID]
            let version = package?.digest == digest ? package?.version : nil
            let install = "install artifact_id=\(Self.evidenceField(artifactID))"
            var installed: InstallResponse
            do {
                installed = try await host.install(artifactID: artifactID, artifactDigest: digest)
            } catch {
                recordEvidence("\(install) result=error", source: version, epoch: epoch)
                throw error
            }
            recordEvidence("\(install) result=\(installed.succeeded ? "succeeded" : "failed") transaction_id=\(Self.evidenceField(installed.transactionID))", source: version, epoch: epoch)
            if installed.succeeded {
                installed.relaunchHint = AppRelaunch.hint(in: root)
            }
            return json(installed)
        case .packageRemove:
            guard case let .packageRemoval(installationID) = facts.detail else { throw ToolDeniedError(message: "the package to remove could not be identified") }
            do { return try await json(host.removePackage(installationID: installationID)) }
            catch let refusal as ApelinError where [.badRequest, .notFound, .conflict].contains(refusal.code) {
                let instead = await removableInstead()
                throw ToolDeniedError(message: refusal.message + instead)
            }
        case .packagePublish:
            guard case let .packagePublish(p) = facts.detail else { throw ToolDeniedError(message: "the packages to publish could not be read") }
            return try await json(host.publishPackages(p))
        case .packageRelease:
            guard case let .packageRelease(r) = facts.detail else { throw ToolDeniedError(message: "the packages to release could not be read") }
            return try await json(host.releasePackages(r))
        case .packageList:
            let projectID = try arguments.argNonEmptyString("project").map { try host.resolveProject($0).id }
            return try await json(host.installations(packageID: arguments.argNonEmptyString("package_id"), projectID: projectID))
        case .deviceRespring: return try await json(host.respring())
        case .packageConfirmLoaded:
            let epoch = workflowEpoch
            let buildID = try arguments.requireString("build_id")
            let target = try arguments.requireString("target")
            let version = buildSources[buildID]
            let check = "load_check build_id=\(Self.evidenceField(buildID)) target=\(Self.evidenceField(target))"
            do {
                let response = try await host.confirmLoaded(
                    buildID: buildID, target: target,
                    respring: arguments.argBool("respring") ?? false,
                    waitSeconds: arguments.argInt("wait_seconds").map { min(HostClient.maximumConfirmWaitSeconds, max(1, $0)) },
                )
                recordEvidence("\(check) loaded=\(response.loaded) marker=\(response.markerLogged)", source: version, epoch: epoch)
                return json(response)
            } catch {
                recordEvidence("\(check) result=error", source: version, epoch: epoch)
                throw error
            }
        case .logRead:
            return try await json(host.readLogs(
                process: arguments.argString("process"), subsystem: arguments.argString("subsystem"),
                listenSeconds: min(HostClient.maximumLogListenSeconds, max(1, arguments.argInt("listen_seconds") ?? HostClient.maximumLogListenSeconds)),
                limit: min(1000, max(1, arguments.argInt("limit") ?? 200)),
            ))
        case .crashList: return try await json(host.listCrashes(process: arguments.argString("process"), limit: min(200, max(1, arguments.argInt("limit") ?? 20))))
        case .crashRead: return try await json(host.readCrash(reportID: arguments.requireString("report_id"), maxBytes: 256 * 1024))
        case .crashSymbolicate: return try await json(host.symbolicateCrash(reportID: arguments.requireString("report_id")))
        case .screenCapture:
            var response = try await host.captureScreen(targetID: arguments.argString("target_id"))
            let image = response.imageData.flatMap { $0.count <= Self.maxImageBytes ? $0 : nil }
            response.imageData = nil
            var result = json(response)
            if let image {
                result.content.append(.image(ImageContent(data: image.base64EncodedString(), mimeType: response.mimeType)))
            }
            return result
        case .screenReadTree: return try await json(host.readUITree(targetID: arguments.argString("target_id")))
        case .screenInteract: return try await json(host.uiAction(targetID: arguments.argString("target_id"), action: Self.uiAction(arguments)))
        case .gitStatus: return try await json(host.gitStatus())
        case .gitDiff: return try await json(host.gitDiff(path: arguments.argNonEmptyString("path"), staged: arguments.argBool("staged") ?? false))
        case .gitStage, .gitUnstage:
            guard let paths = arguments.argStrings("paths"), !paths.isEmpty else { throw ToolArgumentError("paths must be a non-empty list of project-relative paths") }
            return try await json(name == .gitStage ? host.gitStage(paths: paths) : host.gitUnstage(paths: paths))
        case .gitCommit:
            let message = try arguments.requireString("message")
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolArgumentError("the commit message is empty") }
            return try await json(host.gitCommit(message: message, all: arguments.argBool("all") ?? false))
        case .gitInit: return try await json(host.gitInit())
        case .gitFetch, .gitPull:
            let remote = arguments.argNonEmptyString("remote")
            return try await json(name == .gitFetch ? host.gitFetch(remote: remote) : host.gitPull(remote: remote))
        case .gitPush:
            let force: ForcePushApproval? = if case let .forcePush(f) = facts.detail {
                f
            } else {
                nil
            }
            var pushed = try await host.gitPush(
                remote: arguments.argNonEmptyString("remote"), branch: facts.push?.branch, url: force?.url ?? facts.push?.url,
                lease: force.map { GitPushLease(expectedCommit: $0.expectedCommit, localCommit: $0.localCommit) },
            )
            pushed.note = facts.push?.unforced ?? force.map(Self.forcedPushNote)
            return json(pushed)
        case .gitSquash:
            let plan: SquashApproval? = if case let .squash(s) = facts.detail {
                s
            } else {
                nil
            }
            return try await json(squash(plan))
        case .gitClone: return try await json(host.gitClone(url: arguments.requireString("url"), branch: arguments.argNonEmptyString("branch")))
        case .gitRemoteList: return try await json(host.gitRemoteList())
        case .gitRemoteSet: return try await json(host.gitRemoteSet(name: arguments.requireString("name"), url: arguments.requireString("url")))
        case .gitRemoteRemove: return try await json(host.gitRemoteRemove(name: arguments.requireString("name")))
        case .gitResetToRemote:
            guard case let .resetToRemote(reset) = facts.detail else { throw ToolDeniedError(message: "what the reset would discard could not be read") }
            return try await json(host.gitResetToRemote(reset))
        case .gitReadSettings: return try await json(host.gitSettings())
        case .gitSetAuthor: return try await json(host.gitSetAuthor(name: arguments.argString("name"), email: arguments.argString("email")))
        case .gitSaveCredential: return try await json(host.gitSaveCredential(host: arguments.requireString("host"), username: arguments.requireString("username"), token: arguments.requireString("token")))
        case .gitRemoveCredential: return try await json(host.gitRemoveCredential(host: arguments.requireString("host")))
        case .gitCreateRepository:
            guard case let .repositoryCreate(repo) = facts.detail else { throw ToolDeniedError(message: "the repository to create could not be read") }
            return try await json(host.createRepository(repo))
        case .gitForkRepository:
            guard case let .repositoryFork(fork) = facts.detail else { throw ToolDeniedError(message: "the repository to fork could not be read") }
            return try await json(host.forkRepository(fork))
        case .gitCreateIssue:
            guard case let .issueCreate(issue) = facts.detail else { throw ToolDeniedError(message: "the issue to open could not be read") }
            return try await json(host.createIssue(repository: issue.repository, title: issue.title, body: issue.body))
        case .gitCommentIssue:
            guard case let .issueComment(comment) = facts.detail else { throw ToolDeniedError(message: "the issue comment to post could not be read") }
            return try await json(host.commentIssue(comment))
        case .gitListWorkflows:
            let repository = try arguments.requireString("repository").trimmingCharacters(in: .whitespaces)
            return try await json(host.listWorkflows(repository: repository))
        case .gitRunWorkflow:
            guard case let .workflowDispatch(dispatch) = facts.detail else { throw ToolDeniedError(message: "the workflow to run could not be read") }
            return try await json(host.runWorkflow(dispatch))
        case .gitListWorkflowRuns:
            let repository = try arguments.requireString("repository").trimmingCharacters(in: .whitespaces)
            return try await json(host.listWorkflowRuns(
                repository: repository,
                workflow: arguments.argNonEmptyString("workflow")?.trimmingCharacters(in: .whitespaces),
                branch: arguments.argNonEmptyString("branch")?.trimmingCharacters(in: .whitespaces),
                limit: arguments.argInt("limit"),
            ))
        case .modelList:
            return try await json(host.availableModels(providerFilter: arguments.argNonEmptyString("provider")))
        case .conversationCreate:
            let prompt = try arguments.requireString("prompt")
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolArgumentError("the prompt is empty: say what the other conversation should do and deliver")
            }
            let selection = ModelSelectionRequest(
                provider: arguments.argNonEmptyString("provider"),
                model: arguments.argNonEmptyString("model"),
                reasoningEffort: arguments.argNonEmptyString("reasoning_effort"),
                serviceTier: arguments.argNonEmptyString("service_tier"),
            )
            return try await json(host.conversationCreate(prompt: prompt, title: arguments.argNonEmptyString("title"), target: facts.targetProject, modelSelection: selection))
        case .conversationSend:
            let target = try Self.conversation(arguments)
            guard target != sessionID else { throw ToolArgumentError("session_id is this conversation; send to another one") }
            let text = try arguments.requireString("text")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolArgumentError("the message is empty") }
            let selection = ModelSelectionRequest(
                provider: arguments.argNonEmptyString("provider"),
                model: arguments.argNonEmptyString("model"),
                reasoningEffort: arguments.argNonEmptyString("reasoning_effort"),
                serviceTier: arguments.argNonEmptyString("service_tier"),
            )
            return try await json(host.conversationSend(sessionID: target, text: text, modelSelection: selection))
        case .conversationList: return try await json(host.conversationList(target: facts.targetProject))
        case .conversationRead:
            let targetID = try Self.conversation(arguments), afterSeq = arguments.argInt("after_seq").map { UInt64(max(0, $0)) }
            let waitSeconds = Self.conversationWait(arguments), targetProject = facts.targetProject, host = host
            return try await json(Self.untilCancelled(cancellation) {
                try await host.conversationRead(sessionID: targetID, afterSeq: afterSeq, waitSeconds: waitSeconds, target: targetProject)
            })
        case .conversationStop: return try await json(host.conversationStop(sessionID: Self.conversation(arguments), close: arguments.argBool("close") ?? false))
        case .toolchainList: return try await json(host.toolchains())
        case .sdkList: return try await json(host.sdks())
        case .toolchainSetup:
            guard case let .toolchainSetup(setup) = facts.detail else { throw ToolDeniedError(message: "the toolchain to set up could not be identified") }
            return try await json(host.toolchainSetup(productID: setup.productID, components: setup.components))
        case .sdkImport:
            guard case let .sdkImport(imp) = facts.detail else { throw ToolDeniedError(message: "the SDK to import could not be identified") }
            return try await json(host.sdkImport(url: imp.url, branch: imp.branch))
        case .toolchainSelfTest: return try await json(host.toolchainSelfTest(toolchainID: arguments.requireString("toolchain_id")))
        case .projectSetEnvironment: return try await json(setEnvironment(arguments))
        case .feedbackSend:
            guard case let .feedback(f) = facts.detail else { throw ToolDeniedError(message: "the feedback to send could not be read") }
            return try await json(host.sendFeedback(title: f.title, body: f.body))
        case .feedbackRead: return try await json(host.readFeedback(number: FeedbackEdit.number(arguments)))
        case .feedbackEdit:
            guard case let .feedbackEdit(edit) = facts.detail else { throw ToolDeniedError(message: "the edit to make could not be read") }
            return try await json(host.editFeedback(edit))
        }
    }

    /// What a plan run may not do, in words the model can act on; nil when
    /// the call is one a plan can make.
    private func planRefusal(_ tool: InvocationFacts.Tool, arguments: JSONValue) -> String? {
        switch tool {
        case let .toolExtension(t):
            return "This run is a plan: \(t.name) is not a tool a plan uses. Read what you need and answer with the plan instead."
        case let .local(name):
            switch name {
            case .todoList, .todoWrite, .questionAsk:
                return nil
            case .shellRun:
                if arguments.argBool("root") == true {
                    return "This run is a plan: a plan runs nothing as root. Read what you need and answer with the plan instead."
                }
                guard let command = try? CommandClassifier.classify(arguments), case let .argv(argv) = command else {
                    return "This run is a plan: shell_run may run only a read-only preset here (ls, cat, head, tail, wc, file, stat, plutil -p, git status, git diff, git log), as a plain argv. A plan edits, builds and installs nothing: answer with the plan instead."
                }
                let cwd = arguments.argString("cwd") ?? "."
                guard root.mayReach(cwd),
                      ApprovalPresets.default.commands.contains(where: {
                          $0.matches(argv, root: root, workingDirectory: cwd)
                      })
                else {
                    return "This run is a plan: shell_run may run only a read-only preset here (ls, cat, head, tail, wc, file, stat, plutil -p, git status, git diff, git log), as a plain argv. A plan edits, builds and installs nothing: answer with the plan instead."
                }
                return nil
            default:
                guard name.risk == .readOnly else {
                    return "This run is a plan: \(name.rawValue) changes something, and a plan edits, creates, deletes, builds and installs nothing. Read what you need, keep the steps in apelin_todo_write, and answer with the plan instead."
                }
                return nil
            }
        }
    }

    private func executeTodos(_ name: AgentToolName, arguments: JSONValue) throws -> AgentToolResult {
        guard let todos else { throw ToolDeniedError(message: "Todo storage is unavailable.") }
        let tools = TodoTools(store: todos, sessionID: sessionID)
        do {
            return try json(name == .todoList ? tools.list() : tools.write(arguments, workflowIDs: workflowIDs))
        } catch let error as TodoStoreError {
            throw ToolArgumentError(error.errorDescription ?? "The todo list could not be saved.")
        }
    }

    private func executeMemory(_ name: AgentToolName, arguments: JSONValue) throws -> AgentToolResult {
        guard let memory else { throw ToolDeniedError(message: "Memory storage is unavailable.") }
        do {
            if name == .memoryList, arguments.argBool("all_projects") == true {
                guard arguments.argNonEmptyString("project") == nil else {
                    throw ToolArgumentError("Name one project with project, or every project with all_projects, not both.")
                }
                let snapshot = try memory.read()
                return try json(MemoryTools.listEveryProject(snapshot, projects: memoryProjects(snapshot)))
            }
            let tools = try memoryTools(memory, naming: arguments.argNonEmptyString("project"))
            switch name {
            case .memoryList: return try json(tools.list())
            case .memorySave: return try json(tools.save(arguments))
            default: return try json(tools.delete(arguments))
            }
        } catch MemoryStoreError.changed {
            throw ToolDeniedError(message: "Memory changed. Read apelin_memory_list again and respect the user's latest corrections or deletions; do not blindly retry.")
        } catch MemoryStoreError.invalidContent {
            throw ToolArgumentError("Memory needs a nonempty, single-line title and nonempty body, without NUL bytes.")
        } catch MemoryStoreError.full {
            throw ToolArgumentError("Memory is full (\(MemoryStore.maximumRecords) records or \(MemoryStore.maximumContentBytes) content bytes). Consolidate outdated records before adding more.")
        }
    }

    private func setEnvironment(_ arguments: JSONValue) async throws -> ProjectEnvironmentSetToolResponse {
        let toolchainID = arguments.argNonEmptyString("toolchain_id"), sdkID = arguments.argNonEmptyString("sdk_id")
        guard toolchainID != nil || sdkID != nil else { throw ToolArgumentError("name toolchain_id, sdk_id or both") }
        guard ProjectBuildSystem.read(in: root) != .external else {
            throw ToolDeniedError(message: "this workspace builds with its own tools through shell_run; it binds no Apelin toolchain or SDK")
        }
        let checked = try await host.checkEnvironment(toolchainID: toolchainID, sdkID: sdkID)
        let errors = checked.diagnostics.filter { $0.severity == "error" }
        guard errors.isEmpty else { throw ToolDeniedError(message: "refused: " + errors.map(\.message).joined(separator: "; ")) }
        let target = try root.resolveForWrite(ProjectEnvironmentEdit.fileName)
        guard target.exists else { throw PathPolicyError.notFound(ProjectEnvironmentEdit.fileName) }
        let original = try Data(contentsOf: URL(fileURLWithPath: target.finalPath))
        let edit = try ProjectEnvironmentEdit.rebind(original, toolchain: checked.toolchain, sdk: checked.sdk)
        if edit.data != original {
            try target.commit(edit.data, exclusive: false)
        }
        return ProjectEnvironmentSetToolResponse(
            toolchain: checked.toolchain, sdk: checked.sdk, changed: edit.changed,
            warnings: checked.diagnostics.filter { $0.severity == "warning" }.map(\.message),
        )
    }

    private func firstInstallIdentifierHint() async -> String? {
        guard let hint = PlaceholderIdentifiers.buildHint(in: root),
              let installed = try? await host.installations(projectID: project.id), installed.installations.isEmpty else { return nil }
        return hint
    }

    func skillTools() throws -> SkillTools {
        guard let skills else { throw ToolDeniedError(message: "Skills are unavailable.") }
        return SkillTools(directory: skills)
    }

    private func memoryTools(_ store: MemoryStore, naming reference: String?) throws -> MemoryTools {
        guard let reference else {
            let refusal = project.isTemporary
                ? "General Chat has no project of its own: name it with project (its projectID or folder name, as apelin_project_list answers them), or use scope global."
                : nil
            return MemoryTools(store: store, projectID: project.id, newRecordRefusal: refusal)
        }
        let target: ProjectIdentity
        do { target = try host.resolveProject(reference) } catch {
            guard (try? store.read())?.records.contains(where: { $0.projectID == reference }) == true else { throw error }
            return MemoryTools(store: store, projectID: reference, newRecordRefusal: "No project has the id \(reference) now: its memories can be changed or deleted, not added to.")
        }
        guard !target.isTemporary else { throw ToolDeniedError(message: "a temporary chat keeps no memories of its own") }
        return MemoryTools(store: store, projectID: target.id)
    }

    private func memoryProjects(_ snapshot: MemorySnapshot) throws -> [String: MemoryListing.Project] {
        let listing = try host.projects()
        var projects = Dictionary(listing.projects.map { ($0.projectID, MemoryListing.Project(folder: $0.folder, displayName: $0.displayName)) }, uniquingKeysWith: { _, latest in latest })
        guard listing.truncated else { return projects }
        for id in Set(snapshot.records.compactMap(\.projectID)) where projects[id] == nil {
            guard let found = try? host.resolveProject(id), found.id == id else { continue }
            projects[id] = MemoryListing.Project(folder: found.name.rawValue, displayName: nil)
        }
        return projects
    }

    func readRoot(for path: String) -> ScopedRoot {
        readOnlyRoots.root(containing: path)?.root ?? root
    }

    private func readFiles(_ arguments: JSONValue) -> ProjectFileTools {
        guard let readOnly = readOnlyRoots.root(containing: arguments.argString("path") ?? ".") else { return ProjectFileTools(root: root) }
        return ProjectFileTools(root: readOnly.root, shownRoot: readOnly.shownAs)
    }

    private func readOnlyNote(_ tool: InvocationFacts.Tool) -> String {
        guard case let .local(name) = tool, ReadOnlyRoots.tools.contains(name), let note = readOnlyRoots.refusalNote else { return "" }
        return "; " + note
    }

    /// Cancels `body` when `cancellation` fires and stops waiting after `grace` even if `body` ignores cancellation.
    static func untilCancelled<T: Sendable>(_ cancellation: CancellationHandle?, grace: Duration = stopGrace, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = Deadline.Race<T>()
        let work = Task { do { try await race.finish(.success(body())) } catch { race.finish(.failure(error)) } }
        let stop: @Sendable () -> Void = {
            work.cancel()
            Task {
                do { try await Task.sleep(for: grace) } catch { return }
                race.finish(.failure(CancellationError()))
            }
        }
        let registration = cancellation?.onCancel { _ in stop() }
        defer { registration?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.start($0, contenders: [work]) }
        } onCancel: { stop() }
    }

    private func text(_ string: String) -> AgentToolResult {
        AgentToolResult(content: [.text(TextContent(text: string))])
    }

    private func json(_ value: some Encodable) -> AgentToolResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return text(String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self))
    }
}
