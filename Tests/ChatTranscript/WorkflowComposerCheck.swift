import ApelinProtocol
import Foundation

func checkWorkflowComposer() throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func settings(_ project: String?) -> WorkflowSettings {
        WorkflowSettings.effective(project, defaults: defaults)
    }
    let a = WorkflowModel(provider: .openAI, model: "a")
    let b = WorkflowModel(provider: .openAI, model: "b")
    let c = WorkflowModel(provider: .openAI, model: "c")
    check(settings(nil).route(active: false) == .ordinary)
    let global = WorkflowSettings(enabled: true, stages: [a, b, c])
    global.save("workflow.global", defaults: defaults)
    check(settings("one").route(active: false) == .workflow)
    WorkflowSettings().save("workflow.project.one", defaults: defaults)
    check(settings("one").route(active: false) == .ordinary)
    check(settings("one").route(active: true) == .blocked)
    check(settings("two").route(active: true) == .blocked)
    defaults.removeObject(forKey: "workflow.project.one")
    check(settings("one").stages == global.stages)
    check(!global.available(in: [a, b]))
    check(!WorkflowSettings(enabled: true, stages: [a, nil, c]).available(in: [a, b, c]))
    check(WorkflowSettings(enabled: true, stages: [a, a, a]).available(in: [a]))

    let draft = ComposerDraft(text: "goal")
    let revision = UUID()
    func current(_ live: ComposerDraft, _ config: WorkflowSettings, _ latest: UUID?) -> Bool {
        config.matches([a, b, c], editor: draft, live: live, revision: revision, current: latest)
    }
    check(current(draft, global, revision))
    check(!current(draft, global, UUID()))
    check(!current(draft, WorkflowSettings(enabled: true, stages: [a, c, b]), revision))
    check(!current(ComposerDraft(text: draft.text), global, revision))
    var changed = draft
    changed.text += "!"
    check(!current(changed, global, revision))
    changed = draft
    changed.attachments = [ComposerAttachment(name: "file", data: Data())]
    check(!current(changed, global, revision))

    var request = WorkflowRequest(action: .start, design: a, implementation: b, review: c)
    request.revision = revision
    for action in WorkflowAction.allCases {
        request.action = action
        let prompt = AgentPromptRequest(sessionID: "chat", text: draft.text, messageID: draft.id, workflow: request)
        let decoded = try JSONDecoder().decode(AgentPromptRequest.self, from: JSONEncoder().encode(prompt))
        check(decoded.workflow == request && decoded.messageID == draft.id)
        switch action {
        case .start, .revise: check(request.openingModel(phase: nil) == a)
        case .approve, .repair: check(request.openingModel(phase: nil) == b)
        case .retry:
            check(request.openingModel(phase: "design") == a)
            check(request.openingModel(phase: "implementation") == b)
            check(request.openingModel(phase: "review") == c)
        case .cancel, .status, .accept: check(request.openingModel(phase: nil) == nil)
        }
    }
}
