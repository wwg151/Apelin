@testable import ApelinAgentWorker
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
