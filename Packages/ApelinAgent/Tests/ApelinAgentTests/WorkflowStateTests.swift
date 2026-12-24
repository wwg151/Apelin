@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import Testing

struct WorkflowStateTests {
    private func step(_ old: WorkflowState?, _ action: WorkflowAction, text: String = "target") throws -> WorkflowState {
        let m = WorkflowModel(provider: .openAI, model: "mock")
        let request = WorkflowRequest(action: action, design: m, implementation: m, review: m)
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
