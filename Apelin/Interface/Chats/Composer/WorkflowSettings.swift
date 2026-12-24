import ApelinProtocol
import Foundation

struct WorkflowSettings: Codable {
    var enabled = false
    var stages: [WorkflowModel?] = [nil, nil, nil]

    static func load(_ key: String, defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.stages.count == 3 else { return nil }
        return value
    }

    func save(_ key: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }

    static func effective(_ project: String?, defaults: UserDefaults = .standard) -> Self {
        project.flatMap { load("workflow.project." + $0, defaults: defaults) }
            ?? load("workflow.global", defaults: defaults) ?? Self()
    }

    enum Route { case blocked, ordinary, workflow }

    func route(active: Bool) -> Route {
        active ? .blocked : enabled ? .workflow : .ordinary
    }

    func available(in choices: [WorkflowModel]) -> Bool {
        stages.count == 3 && stages.allSatisfy { $0.map { choices.contains($0) } == true }
    }

    func matches(_ models: [WorkflowModel], editor: ComposerDraft, live: ComposerDraft, revision: UUID?, current: UUID?) -> Bool {
        enabled && stages.compactMap { $0 } == models && revision == current
            && live.id == editor.id && live.text == editor.text && live.attachments.isEmpty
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
        case .cancel, .status, .accept: nil
        }
    }
}
