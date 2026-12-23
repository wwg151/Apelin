import Foundation

/// The sidebar's tree projects saved parent links: every conversation stays
/// visible, and hidden delegated work shows on its ancestor.
func checkSidebarTree() throws {
    func chat(_ title: String, parent: ChatSummary? = nil, kind: ChatRelationship? = nil, hours: Double = 0) -> ChatSummary {
        var value = ChatSummary(title: title, lastInteraction: Date(timeIntervalSince1970: 100 + hours), projectName: "Tree")
        value.parentChatID = parent?.id
        value.relationship = kind
        return value
    }
    let root = chat("Root")
    let second = chat("Second", parent: root, kind: .derived, hours: -1)
    let helper = chat("Docs", parent: root, kind: .derived, hours: 1)
    var worker = chat("Research", parent: helper, kind: .derived, hours: 2)
    worker.isWorking = true
    let leaf = chat("Independent")
    let all = [root, second, helper, worker, leaf]
    let tree = SidebarTree(all)
    precondition(Set(tree.roots(query: "").map(\.id)) == [root.id, leaf.id], "children are not top-level duplicates")
    let collapsed = tree.rows(under: root.id, expanded: [], query: "")
    precondition(collapsed.count == 1 && collapsed[0].working, "hidden work is visible on the parent")
    let openRoot: Set<String> = [SidebarTree.Item.chat(root.id).storageKey]
    let categories = tree.rows(under: root.id, expanded: openRoot, query: "")
    precondition(categories.map(\.item) == [.chat(root.id), .group(root.id)])
    precondition(tree.rows(under: leaf.id, expanded: [], query: "").first?.expandable == false, "leaves have no empty categories")

    let revealed = tree.revealing(worker.id, in: [])
    let deep = tree.rows(under: root.id, expanded: revealed, query: "")
    precondition(deep.contains { $0.item == .chat(worker.id) && $0.depth == 4 }, "recursive delegated hierarchy")
    precondition(deep.contains { $0.item == .chat(second.id) }, "a revealed group lists its own children")
    precondition(!deep.contains { $0.item == .chat(leaf.id) }, "revealing a path does not open an unrelated root")
    // Expanding only the root's chat key shows the group, not its children.
    let groupOnly = tree.rows(under: root.id, expanded: openRoot.union([SidebarTree.Item.group(root.id).storageKey]), query: "")
    precondition(groupOnly.contains { $0.item == .chat(helper.id) } && !groupOnly.contains { $0.item == .chat(worker.id) },
                 "a collapsed child group hides its deeper delegates")
    precondition(Set(deep.map(\.item)).count == deep.count, "each node appears once")
    let children = deep.compactMap { row -> UUID? in
        guard let id = row.item.chatID, tree.parents[id] == root.id else { return nil }
        return id
    }
    precondition(children == [helper.id, second.id], "delegated siblings are newest first")
    precondition(deep.first { $0.item == .chat(helper.id) }?.isLast == false)
    precondition(deep.first { $0.item == .chat(second.id) }?.isLast == true)
    precondition(deep.first { $0.item == .chat(worker.id) }?.guides.contains(true) == true, "nested rows carry continuing ancestor guides")

    let search = tree.rows(under: root.id, expanded: [], query: "research")
    precondition(search.contains { $0.item == .chat(worker.id) } && search.contains { $0.item == .chat(root.id) }, "search reveals matching descendants with ancestry")
    precondition(search.contains { $0.item == .group(root.id) } && !search.contains { $0.item == .chat(second.id) }, "unrelated siblings stay out of search")
    let byBody = tree.rows(under: root.id, expanded: [], query: "NOT-A-TITLE", extra: [second.id])
    precondition(byBody.contains { $0.item == .chat(second.id) } && !byBody.contains { $0.item == .chat(helper.id) }, "a body match reveals only its own path")
    precondition(tree.roots(query: "missing").isEmpty)
    precondition(tree.rows(under: root.id, expanded: [], query: "").count == 1, "search expansion does not mutate stored state")

    var pinned = worker
    pinned.isPinned = true
    let pinTree = SidebarTree([root, helper, pinned])
    precondition(pinTree.roots(query: "").count == 1 && pinTree.roots(query: "")[0].isPinned, "pinning descendants promotes one root")
    worker.isWorking = false
    worker.isUnread = true
    let unreadTree = SidebarTree([root, helper, worker])
    precondition(unreadTree.rows(under: root.id, expanded: [], query: "").first?.unread == true, "hidden unread work shows on the parent")

    let orphan = SidebarTree([helper, worker])
    precondition(orphan.roots(query: "").map(\.id) == [helper.id], "deleting a parent preserves its child subtree")
    var foreign = root
    foreign.projectName = "Elsewhere"
    precondition(SidebarTree([foreign, helper]).roots(query: "").count == 2, "cross-project parent links do not nest")
    var cycleRoot = root
    cycleRoot.parentChatID = worker.id
    cycleRoot.relationship = .derived
    let cycle = SidebarTree([cycleRoot, helper, worker])
    precondition(cycle.roots(query: "").count == 3, "cycle nodes remain visible as roots")
    var selfLink = leaf
    selfLink.parentChatID = leaf.id
    selfLink.relationship = .derived
    precondition(SidebarTree([selfLink]).roots(query: "").count == 1)

    let encoded = try JSONEncoder().encode(helper)
    let decoded = try JSONDecoder().decode(ChatSummary.self, from: encoded)
    precondition(decoded == helper)
    var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    for key in ["parentChatID", "relationship"] { legacy.removeValue(forKey: key) }
    let old = try JSONDecoder().decode(ChatSummary.self, from: JSONSerialization.data(withJSONObject: legacy))
    precondition(old.parentChatID == nil && old.relationship == nil)
    print("ok: delegated conversation tree, categories, reveal/search, guides, pinning, orphans, cycles and persistence")
}
