import ApelinProtocol
import Foundation

struct WorkflowSettings: Codable {
    enum ModelMode: String, Codable { case single, multi }

    static let didChange = Notification.Name("WorkflowSettings.didChange")
    // Only a single-model plan submission can opt in temporarily.
    private var singlePlan = false
    var enabled: Bool { modelMode == .multi || singlePlan }
    var modelMode: ModelMode = .single
    var stages: [WorkflowModel?] = [nil, nil, nil]

    private enum CodingKeys: String, CodingKey { case modelMode, stages }
    private enum LegacyKeys: String, CodingKey { case enabled }

    init(singlePlan: Bool = false, modelMode: ModelMode = .single, stages: [WorkflowModel?] = [nil, nil, nil]) {
        self.singlePlan = singlePlan
        self.modelMode = modelMode
        self.stages = stages
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let mode = try values.decodeIfPresent(ModelMode.self, forKey: .modelMode) {
            modelMode = mode
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            modelMode = try legacy.decodeIfPresent(Bool.self, forKey: .enabled) == true ? .multi : .single
        }
        stages = try values.decodeIfPresent([WorkflowModel?].self, forKey: .stages) ?? [nil, nil, nil]
    }

    private static func modeKey(_ chat: UUID) -> String {
        "workflow.mode.conversation." + chat.uuidString
    }

    static func forget(_ chat: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: modeKey(chat))
    }

    func save(project: String, chat: UUID, defaults: UserDefaults = .standard) {
        // Keep the project's stage choices, never its opt-in to collaboration.
        guard let data = try? JSONEncoder().encode(Self(stages: stages)) else { return }
        let key = "workflow.project." + project
        if let original = defaults.object(forKey: key) {
            let previous = (original as? Data).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
            if previous?.stages.count != 3 {
                defaults.set(original, forKey: "workflow.unreadable.\(project).\(UUID().uuidString)")
            }
        }
        defaults.set(data, forKey: key)
        defaults.set(modelMode.rawValue, forKey: Self.modeKey(chat))
        NotificationCenter.default.post(name: Self.didChange, object: project)
    }

    static func effective(_ project: String?, chat: UUID, defaults: UserDefaults = .standard) -> Self {
        guard let project else { return Self() }
        var result = Self()
        if defaults.string(forKey: modeKey(chat)) == ModelMode.multi.rawValue { result.modelMode = .multi }
        // persisted-read: keep stage choices from legacy projects, but ignore their shared mode.
        if let data = defaults.data(forKey: "workflow.project." + project),
           let value = try? JSONDecoder().decode(Self.self, from: data), value.stages.count == 3 {
            result.stages = value.stages
        }
        return result
    }

    enum Route: Equatable { case blocked, ordinary, workflow, supplement(WorkflowRequest) }

    func route(status: WorkflowStatus?, running: Bool) -> Route {
        guard let status, status.phase != "ended" else { return enabled ? .workflow : .ordinary }
        guard running, ["design", "implementation", "review"].contains(status.phase) else { return .blocked }
        var request = status.choices
        request.action = .supplement
        request.revision = status.revision
        request.changeModels = nil
        return .supplement(request)
    }

    func resolvedStages(single: WorkflowModel?) -> [WorkflowModel]? {
        guard enabled else { return nil }
        if modelMode == .single {
            guard let single else { return nil }
            return Array(repeating: single, count: 3)
        }
        let configured = stages.compactMap { $0 }
        return configured.count == 3 ? configured : nil
    }

    func available(in choices: [WorkflowModel], single: WorkflowModel? = nil) -> Bool {
        resolvedStages(single: single)?.allSatisfy(choices.contains) == true
    }

    func matches(_ models: [WorkflowModel], single: WorkflowModel? = nil, editor: ComposerDraft, live: ComposerDraft, revision: UUID?, current: UUID?) -> Bool {
        enabled && resolvedStages(single: single) == models && revision == current
            && live.id == editor.id && live.text == editor.text && live.attachments == editor.attachments
    }
}

/// A decision belongs to one frozen report. Never reuse an index in a later round.
struct WorkflowReviewDraft: Codable, Sendable, Equatable {
    let revision: UUID
    var selected: Set<Int> = []
    var notes = ""

    func repairText(for issues: [String]) -> String {
        let picked = issues.indices.filter(selected.contains).map { issues[$0] }.joined(separator: "\n")
        return [picked, notes].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension WorkflowStatus {
    func reviewDraft(restoring saved: WorkflowReviewDraft?) -> WorkflowReviewDraft? {
        guard phase == "decision" else { return nil }
        guard var saved, saved.revision == revision else { return WorkflowReviewDraft(revision: revision) }
        saved.selected.formIntersection(issues.indices)
        return saved
    }
}

extension WorkflowRequest {
    func openingModel(phase: String?) -> WorkflowModel? {
        switch action {
        case .start, .revise: design
        case .approve, .repair: implementation
        case .retry:
            switch phase {
            case "implementation": implementation
            case "review": review
            default: design
            }
        case .cancel, .status, .accept, .supplement: nil
        }
    }
}
