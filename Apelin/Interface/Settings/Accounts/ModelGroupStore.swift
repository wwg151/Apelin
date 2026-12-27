import ApelinCore
import ApelinProtocol
import Foundation

enum ModelGroupStore {
    private static let key = "chat.modelGroups"
    private static let selectedKey = "chat.selectedModelGroup"

    private static func read() throws -> PreservedList<AgentModelGroup> {
        guard let data = UserDefaults.standard.data(forKey: key) else { return PreservedList() }
        return try JSONDecoder().decode(PreservedList<AgentModelGroup>.self, from: data)
    }

    static var groups: [AgentModelGroup] { (try? read().items) ?? [] }

    static var selected: AgentModelGroup? {
        guard let id = UserDefaults.standard.string(forKey: selectedKey) else { return nil }
        return groups.first { $0.id == id && !$0.members.isEmpty }
    }

    static func select(_ group: AgentModelGroup?) {
        UserDefaults.standard.set(group?.id, forKey: selectedKey)
        NotificationCenter.default.post(name: .composerModelSelectionChanged, object: nil)
    }

    static func change(_ edit: (inout [AgentModelGroup]) -> Void) throws {
        var list = try read()
        edit(&list.items)
        UserDefaults.standard.set(try JSONEncoder().encode(list), forKey: key)
        if selected == nil { UserDefaults.standard.removeObject(forKey: selectedKey) }
        Task { await WeChatModelList.pushIfChanged() }
        NotificationCenter.default.post(name: .composerModelSelectionChanged, object: nil)
    }
}

/// Capture once at submit, before opening a session or preparing attachments.
struct ChatModelChoice {
    let group: AgentModelGroup?
    let single: ComposerModelSelection?
    var provider: AgentProvider? { group?.members.first?.provider ?? single?.provider }
    var model: String? { group?.members.first?.model ?? single?.model }

    init(group: AgentModelGroup?, single: ComposerModelSelection?) {
        self.group = group
        self.single = group == nil ? single : nil
    }

    @MainActor init(summary: ChatSummary?) {
        if let id = summary?.modelGroupID {
            // A deleted group must not silently become its first member.
            self.init(group: ModelGroupStore.groups.first { $0.id == id && !$0.members.isEmpty }, single: nil)
        } else if let provider = summary?.modelProvider, let model = summary?.modelName, !model.isEmpty {
            self.init(group: nil, single: .selection(provider: provider, model: model, in: AccountCatalogCache.shared.cachedAccounts))
        } else {
            self.init(group: ModelGroupStore.selected, single: ComposerModelSelection.current)
        }
    }
}
