@testable import ApelinAgentWorker
import struct ApelinCore.TodoRecord
import struct ApelinCore.TodoStore
import ApelinProtocol
import Foundation
import Testing

struct WorkflowStateTests {
    private func step(_ old: WorkflowState?, _ action: WorkflowAction, text: String = "target") throws -> WorkflowState {
        let m = WorkflowModel(provider: .openAI, model: "mock")
        var request = WorkflowRequest(action: action, design: m, implementation: m, review: m)
        request.revision = old?.revision
        return try WorkflowState.decide(old, request: request, text: text, id: UUID())
    }

    @Test func workflowAttachmentIntegrity() throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let root = try ScopedRoot(home.projectURL)
        let file = PromptFile(name: "note.txt", mimeType: "text/plain", data: Data("note".utf8))
        let saved = try WorkflowFile.save(file, in: root)
        let restored = try JSONDecoder().decode(WorkflowFile.self, from: JSONEncoder().encode(saved))
        #expect(try restored.read(in: root).data == file.data)
        let url = home.projectURL.appendingPathComponent(saved.attachment.path)
        try Data("edit".utf8).write(to: url)
        #expect(throws: ApelinError.self) { try restored.read(in: root) }
        try FileManager.default.removeItem(at: url)
        #expect(throws: ApelinError.self) { try restored.read(in: root) }
    }

    @Test func workflowTodosFollowTheApprovedRevision() throws {
        let h = try ToolHarness(decision: .approve(.once))
        defer { h.remove() }
        let store = TodoStore(root: h.home.projectURL)
        let other = TodoRecord(title: "Existing", status: .completed, sessionID: "chat")
        try store.replace([other], for: "chat")
        var state = try step(nil, .start)
        try state.publishDesign("Plan\n- [ ] Edit\n- [ ] Verify", store: store, session: "chat")
        var items = store.list(for: "chat").items
        try #require(items.map(\.title) == ["Existing", "Edit", "Verify"])
        #expect(items[0] == other && state.phase == .approval)
        let tools = TodoTools(store: store, sessionID: "chat")
        let ids = Set(items.dropFirst().map(\.id))
        func save(_ list: [TodoRecord]) throws {
            _ = try tools.write(.object(["items": .array(list.map {
                .object(["id": .string($0.id), "title": .string($0.title), "status": .string($0.status.rawValue)])
            })]), workflowIDs: ids)
        }
        items[0].status = .pending
        #expect(throws: ToolArgumentError.self) { try save(items) }
        items[0] = other
        items[1].status = .inProgress
        items[2].status = .completed
        #expect(throws: ToolArgumentError.self) { try save(items) }
        items[2].status = .pending
        try save(items)
        state.refreshSteps(store: store, session: "chat")
        #expect(state.steps?.first?.status == .inProgress)
        try state.publishDesign("Replacement", store: store, session: "chat")
        #expect(store.list(for: "chat").items.map(\.title) == ["Existing", "Replacement"])
    }

    @Test func engineeringEvidenceTracksTheBuiltSourceAcrossTools() async throws {
        let h = try ToolHarness(decision: .approve(.once))
        defer { h.remove() }
        try h.home.write("Test.swift", "let version = 1")
        let built = try WorkflowSnapshot.capture(root: h.home.projectURL)
        await h.runner.setWorkflowStage("implementation")
        _ = try await h.run(.projectBuild, [:], callID: "build")
        try h.home.write("Test.swift", "let version = 2")
        _ = try await h.run(.packageInstall, ["artifact_id": "artifact-1", "artifact_digest": "deb-digest-1"], callID: "install")
        _ = try await h.run(.packageConfirmLoaded, ["build_id": "build-1", "target": "SpringBoard"], callID: "load")
        _ = try await h.run(.packageConfirmLoaded, ["build_id": "other", "target": "SpringBoard"], callID: "other")
        var state = try step(nil, .start)
        state.mergeEvidence(await h.runner.workflowBuildStatus())
        state.submitted = built
        let card = state.verification
        #expect(card.contains("build_id=build-1 result=succeeded"))
        #expect(card.contains("install artifact_id=artifact-1 result=succeeded"))
        #expect(card.contains("load_check build_id=build-1 target=SpringBoard loaded=true"))
        #expect(!card.contains("build_id=other") && card.contains("Other or unbound: 1"))
        state.submitted = try WorkflowSnapshot.capture(root: h.home.projectURL)
        #expect(state.verification.contains("Build: 未验证") && state.verification.contains("Other or unbound: 4"))
        await h.runner.setWorkflowStage("implementation")
        #expect(await h.runner.workflowBuildStatus() == nil)
        _ = try await h.run(.packageConfirmLoaded, ["build_id": "build-1", "target": "SpringBoard"], callID: "later")
        let later = await h.runner.workflowBuildStatus()
        #expect(later?.hasSuffix(" source=unbound") == true)
    }

    @Test func stagePermissions() async throws {
        let harness = try ToolHarness()
        await harness.runner.setWorkflowStage("design")
        _ = try await harness.run(.fileList)
        await #expect(throws: ToolDeniedError.self) { try await harness.run(.fileWrite) }
        await #expect(throws: ToolDeniedError.self) { try await harness.run(.fileRead, ["path": "../outside"]) }
        for stage in ["review", "unknown"] {
            await harness.runner.setWorkflowStage(stage)
            await #expect(throws: ToolDeniedError.self) { try await harness.run(.fileList) }
        }
        await harness.runner.setWorkflowStage(nil)
        _ = try await harness.run(.fileList)
    }

    @Test func approvalNotesCarryIntoBuildPrompt() throws {
        var state = try step(nil, .start)
        state.phase = .approval
        state.plan = "approved plan"
        var request = state.choices
        request.action = .approve
        request.revision = state.revision
        request.approvalNotes = "  Keep tests unchanged.  "
        let id = UUID()
        let approved = try WorkflowState.decide(state, request: request, text: "Approve Plan", id: id)
        #expect(approved.phase == .implementation && approved.approvalNotes == "Keep tests unchanged.")
        let approvedPrompt = try approved.input()
        #expect(approvedPrompt.contains("User notes on approved plan:\nKeep tests unchanged."))
        #expect(approved.decisions[id] == "approve: Approve Plan\n\nKeep tests unchanged.")
        let restored = try JSONDecoder().decode(WorkflowState.self, from: JSONEncoder().encode(approved))
        #expect(restored.approvalNotes == "Keep tests unchanged.")
        var repair = restored
        repair.phase = .decision
        var repairRequest = repair.choices
        repairRequest.action = .repair
        repairRequest.revision = repair.revision
        let repaired = try WorkflowState.decide(repair, request: repairRequest, text: "Fix [R1-1]", id: UUID())
        #expect(repaired.approvalNotes == "Keep tests unchanged.")
        let repairedPrompt = try repaired.input()
        #expect(repairedPrompt.contains("User notes on approved plan:\nKeep tests unchanged."))
        request.approvalNotes = "   "
        let blank = try WorkflowState.decide(state, request: request, text: "Approve Plan", id: UUID())
        let blankPrompt = try blank.input()
        #expect(blank.approvalNotes == nil && !blankPrompt.contains("User notes on approved plan:"))
    }

    @Test func revisionAndFrozenModels() throws {
        var state = try step(nil, .start)
        state.phase = .approval
        var request = state.choices
        request.action = .approve
        #expect(throws: ApelinError.self) { try WorkflowState.decide(state, request: request, text: "approve", id: UUID()) }
        request.revision = state.revision
        request.review.model = "changed"
        #expect(throws: ApelinError.self) { try WorkflowState.decide(state, request: request, text: "approve", id: UUID()) }
        request.changeModels = true
        let changed = try WorkflowState.decide(state, request: request, text: "approve", id: UUID())
        #expect(changed.revision != state.revision && changed.choices.review.model == "changed")
    }

    @Test func resumeAndSelectIssues() throws {
        var state = try step(nil, .start)
        state.phase = .review
        state.appendReview("RISK: path:1")
        state = try step(JSONDecoder().decode(WorkflowState.self, from: JSONEncoder().encode(state)), .retry)
        state.appendReview("NOTE: path:2")
        #expect(state.issues == ["[R1-B1-1] RISK: path:1", "[R1-B2-1] NOTE: path:2"])
        state.phase = .decision
        let repair = try step(state, .repair, text: state.issues[1])
        #expect(repair.batches == nil && repair.history?.first?.instruction == state.issues[1])
    }

    @Test func gatesAndRecovery() throws {
        var state = try step(nil, .start)
        #expect(throws: ApelinError.self) { try step(state, .approve) }
        state.phase = .approval
        state.plan = "approved"
        #expect(try step(state, .revise, text: "change").phase == .design)
        #expect(throws: ApelinError.self) { try step(state, .retry) }
        state = try step(state, .approve)
        #expect(state.phase == .implementation)
        state.phase = .review
        state.delivery = "saved"
        let restored = try JSONDecoder().decode(WorkflowState.self, from: JSONEncoder().encode(state))
        state = try step(restored, .retry)
        #expect(state.phase == .review && state.delivery == "saved" && state.decisions.count == 3)
        #expect(throws: ApelinError.self) { try step(state, .repair) }
        state.phase = .decision
        #expect(try step(state, .repair, text: "selected defect").instruction == "selected defect")
        #expect(try step(state, .accept).phase == .ended)
        #expect(try step(state, .cancel).phase == .ended)
        state.build = "build_id=stale result=ok source=old"
        #expect(!state.verification.contains("build_id=stale"))
        #expect(state.verification.contains("Build: 未验证 / Unverified"))
    }
}
