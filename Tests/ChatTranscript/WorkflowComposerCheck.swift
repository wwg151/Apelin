import ApelinProtocol
import Foundation

func checkWorkflowComposer() throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = UUID(), other = UUID()
    func settings(_ project: String?, chat: UUID) -> WorkflowSettings {
        WorkflowSettings.effective(project, chat: chat, defaults: defaults)
    }
    func settings(_ project: String?) -> WorkflowSettings {
        settings(project, chat: project == "one" ? first : other)
    }
    let revision = UUID()
    defaults.set(try JSONEncoder().encode(WorkflowSettings(modelMode: .multi)), forKey: "workflow.project.one")
    check(settings("one").modelMode == .single)
    let a = WorkflowModel(provider: .openAI, model: "a")
    let b = WorkflowModel(provider: .openAI, model: "b")
    let c = WorkflowModel(provider: .openAI, model: "c")
    check(settings(nil).route(status: nil, running: false) == .ordinary)
    let multiSettings = WorkflowSettings(modelMode: .multi, stages: [a, b, c])
    defaults.set(try JSONEncoder().encode(multiSettings), forKey: "workflow.global")
    check(settings(nil).route(status: nil, running: false) == .ordinary)
    check(settings("one").route(status: nil, running: false) == .ordinary)
    multiSettings.save(project: "one", chat: first, defaults: defaults)
    check(settings("one").route(status: nil, running: false) == .workflow)
    check(settings("one").resolvedStages(single: nil) == [a, b, c])
    check(settings("two").route(status: nil, running: false) == .ordinary)
    check(settings("one", chat: other).modelMode == .single)
    check(settings("one", chat: other).stages == [a, b, c])
    let choices = WorkflowRequest(action: .start, design: a, implementation: b, review: c)
    for phase in ["design", "implementation", "review", "approval", "decision"] {
        let status = WorkflowStatus(phase: phase, revision: revision, choices: choices, checkpoint: nil, issues: [])
        check(settings("one").route(status: status, running: false) == .blocked)
        var request = choices
        request.action = .supplement
        request.revision = revision
        let waits = phase == "approval" || phase == "decision"
        let expected: WorkflowSettings.Route = waits ? .blocked : .supplement(request)
        check(settings("one").route(status: status, running: true) == expected)
    }
    check(!multiSettings.available(in: [a, b]))
    check(WorkflowSettings(modelMode: .multi, stages: [a, a, a]).available(in: [a]))
    let singleSettings = WorkflowSettings(singlePlan: true, stages: [b, c, a])
    check(singleSettings.resolvedStages(single: a) == [a, a, a])
    check(singleSettings.available(in: [a], single: a))
    check(singleSettings.route(status: nil, running: false) == .workflow)
    check(WorkflowSettings(modelMode: .multi, stages: [a, b, c]).route(status: nil, running: false) == .workflow)
    check(!singleSettings.available(in: [b, c], single: a))
    check(multiSettings.resolvedStages(single: b) == [a, b, c])
    let incomplete = WorkflowSettings(modelMode: .multi, stages: [a, nil, c])
    check(incomplete.route(status: nil, running: false) == .workflow)
    check(incomplete.resolvedStages(single: a) == nil)
    check(!incomplete.available(in: [a, b, c], single: a))
    check(singleSettings.resolvedStages(single: nil) == nil)
    check(!singleSettings.available(in: [a, b, c], single: nil))
    check(!multiSettings.matches([a, b, c], single: b, editor: ComposerDraft(text: "goal"), live: ComposerDraft(text: "goal"), revision: UUID(), current: UUID()))
    var switched = multiSettings
    switched.modelMode = .single
    switched.save(project: "one", chat: first, defaults: defaults)
    check(settings("one").route(status: nil, running: false) == .ordinary)
    switched = settings("one")
    switched.modelMode = .multi
    switched.save(project: "one", chat: first, defaults: defaults)
    check(settings("one").resolvedStages(single: c) == [a, b, c])
    let damaged = Data("{".utf8)
    defaults.set(damaged, forKey: "workflow.project.broken")
    check(settings("broken").modelMode == .single)
    check(defaults.data(forKey: "workflow.project.broken") == damaged)
    multiSettings.save(project: "broken", chat: other, defaults: defaults)
    WorkflowSettings.forget(other, defaults: defaults)
    check(settings("broken").modelMode == .single)
    check(settings("one").modelMode == .multi)
    check(settings("broken").stages == [a, b, c])
    check(defaults.dictionaryRepresentation().contains { key, value in
        key.hasPrefix("workflow.unreadable.broken.") && (value as? Data) == damaged
    })
    let encodedLegacy = try JSONEncoder().encode(multiSettings)
    var legacyObject = try JSONSerialization.jsonObject(with: encodedLegacy) as! [String: Any]
    legacyObject["enabled"] = false
    defaults.set(try JSONSerialization.data(withJSONObject: legacyObject), forKey: "workflow.project.old")
    check(settings("old").route(status: nil, running: false) == .ordinary)
    check(settings("old").stages == [a, b, c])
    legacyObject["enabled"] = true
    legacyObject.removeValue(forKey: "modelMode")
    let migratedLegacy = try JSONDecoder().decode(WorkflowSettings.self, from: JSONSerialization.data(withJSONObject: legacyObject))
    check(migratedLegacy.enabled && migratedLegacy.modelMode == .multi && migratedLegacy.stages == [a, b, c])
    let legacyDisabled = try JSONDecoder().decode(WorkflowSettings.self, from: Data("{\"enabled\":false,\"stages\":[null,null,null]}".utf8))
    check(!legacyDisabled.enabled && legacyDisabled.modelMode == .single)

    let draft = ComposerDraft(text: "goal")
    func current(_ live: ComposerDraft, _ config: WorkflowSettings, _ latest: UUID?) -> Bool {
        config.matches([a, b, c], editor: draft, live: live, revision: revision, current: latest)
    }
    check(multiSettings.matches([a, b, c], editor: draft, live: draft, revision: revision, current: revision))
    check(!singleSettings.matches([a, a, a], single: nil, editor: draft, live: draft, revision: revision, current: revision))
    check(!singleSettings.matches([a, a, a], single: b, editor: draft, live: draft, revision: revision, current: revision))
    check(!current(draft, multiSettings, UUID()))
    check(!current(draft, WorkflowSettings(modelMode: .multi, stages: [a, c, b]), revision))
    check(!current(ComposerDraft(text: draft.text), multiSettings, revision))
    var changed = draft
    changed.text += "!"
    check(!current(changed, multiSettings, revision))
    changed = draft
    changed.attachments = [ComposerAttachment(name: "file", data: Data())]
    check(!current(changed, multiSettings, revision))

    let attached = changed
    check(multiSettings.matches([a, b, c], editor: attached, live: attached, revision: revision, current: revision))
    changed.attachments[0].data = Data([1])
    check(!multiSettings.matches([a, b, c], editor: attached, live: changed, revision: revision, current: revision))
    let onlyFile = ComposerDraft(attachments: attached.attachments)
    check(onlyFile.submission?.id == onlyFile.id && onlyFile.submission?.text.isEmpty == false)
    check(onlyFile.submission?.confirmation.contains("file") == true)
    check(ComposerDraft(text: "  ").submission == nil)

    let stages = settings("one").resolvedStages(single: c)!
    var request = WorkflowRequest(action: .start, design: stages[0], implementation: stages[1], review: stages[2])
    request.revision = revision
    request.approvalNotes = "Keep tests unchanged"
    for action in WorkflowAction.allCases {
        request.action = action
        let prompt = AgentPromptRequest(sessionID: "chat", text: draft.text, messageID: draft.id, workflow: request)
        let decoded = try JSONDecoder().decode(AgentPromptRequest.self, from: JSONEncoder().encode(prompt))
        check(decoded.workflow == request && decoded.workflow?.approvalNotes == "Keep tests unchanged" && decoded.messageID == draft.id)
        switch action {
        case .start, .revise: check(request.openingModel(phase: nil) == a)
        case .approve, .repair: check(request.openingModel(phase: nil) == b)
        case .retry:
            check(request.openingModel(phase: "design") == a)
            check(request.openingModel(phase: "implementation") == b)
            check(request.openingModel(phase: "review") == c)
        case .cancel, .status, .accept, .supplement: check(request.openingModel(phase: nil) == nil)
        }
    }
}
