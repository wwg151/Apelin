import SnapKit
import Then
import UIKit

/// The middle page of the sidebar, ported from Luros: the open workspace's
/// conversations, pinned first and then by the day they were last used, under
/// a search field that stays where it is.
///
/// A conversation an agent opened is listed under its opener's "Delegated
/// Chats" group, recursively. The tree only projects the saved parent links;
/// a missing parent, a cross-project link or a cycle never hides a chat.
final class SidebarSessionsController: UIViewController, UITableViewDelegate {
    private enum Section: Hashable {
        case pinned, day(Date)
    }

    private struct Row: Equatable {
        let item: SidebarTree.Item
        let node: SidebarTree.Row
        let summary: ChatSummary?
        let title: String
    }

    private static let expansionKey = "sidebar.expandedConversations.v1"

    var onSelect: ((ChatSummary?, _ picked: Bool) -> Void)?
    var onSendPrompt: ((String) -> Void)?
    var onDeleted: ((UUID) -> Void)?

    var runtime: ChatRuntime! {
        didSet { if isViewLoaded { refresh() } }
    }

    private var projectName: String?
    private var chats: [ChatSummary] = []
    private var query = ""
    private var selectedID: UUID?
    private var tree = SidebarTree([])
    private var rows: [SidebarTree.Item: Row] = [:]
    /// IDs are globally unique; switching projects keeps each one's choices.
    private var expanded = Set(UserDefaults.standard.stringArray(forKey: SidebarSessionsController.expansionKey) ?? [])

    private static let relativeDayFormatter = DateFormatter().then {
        $0.dateStyle = .medium
        $0.timeStyle = .none
        $0.doesRelativeDateFormatting = true
        $0.formattingContext = .beginningOfSentence
    }

    private static let dayHeading = Date.FormatStyle(capitalizationContext: .beginningOfSentence)

    var summaries: [ChatSummary] { chats }

    private lazy var searchField = SidebarSearchField(placeholder: "Search chats").then {
        $0.onChange = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard trimmed != query else { return }
            query = trimmed
            dataSource.resetPacing()
            applySnapshot()
        }
    }

    private lazy var newChatButton = UIButton(type: .system).then {
        $0.setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
        $0.accessibilityLabel = String(localized: "New Chat")
        $0.addAction(UIAction { [weak self] _ in self?.startNewChat() }, for: .touchUpInside)
    }

    private let defaultEmptyView = EmptyStateView(symbolName: "bubble.left.and.bubble.right.fill", text: String(localized: "No chats yet. Tap “New Chat” to start one."), showsText: false)
    private let searchEmptyView = EmptyStateView(symbolName: "magnifyingglass", text: String(localized: "No matching conversations"), showsText: true)

    private let tableView = FirstFillTableView(frame: .zero, style: .insetGrouped).then {
        $0.backgroundColor = .clear
        $0.selectionFollowsFocus = false
        $0.alwaysBounceVertical = true
        $0.register(SidebarTreeCell.self, forCellReuseIdentifier: "chat")
    }

    private lazy var dataSource = TableDataSource<Section, SidebarTree.Item, Row>(tableView: tableView, identifier: \.item) { [weak self] table, indexPath, row in
        guard let cell = table.dequeueReusableCell(withIdentifier: "chat", for: indexPath) as? SidebarTreeCell else {
            return UITableViewCell()
        }
        cell.configure(row: row.node, summary: row.summary, title: row.title)
        cell.onToggle = { [weak self] in self?.toggle(row.item) }
        return cell
    }.then {
        $0.allowsEditing = true
        $0.defaultRowAnimation = .fade
        $0.headerTitle = { SidebarSessionsController.title(for: $0) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let center = NotificationCenter.default
        for name in [
            NSNotification.Name.NSCalendarDayChanged,
            NSNotification.Name.NSSystemTimeZoneDidChange,
            NSLocale.currentLocaleDidChangeNotification,
            UIApplication.willEnterForegroundNotification,
        ] {
            center.addObserver(self, selector: #selector(datePresentationChanged), name: name, object: nil)
        }
        view.addSubview(searchField)
        view.addSubview(newChatButton)
        view.addSubview(tableView)
        searchField.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(2)
            make.leading.equalToSuperview().offset(16)
            make.trailing.equalTo(newChatButton.snp.leading).offset(-8)
        }
        newChatButton.snp.makeConstraints { make in
            make.centerY.equalTo(searchField)
            make.trailing.equalToSuperview().offset(-16)
            make.size.equalTo(40)
        }
        tableView.snp.makeConstraints { make in
            make.top.equalTo(searchField.snp.bottom).offset(8)
            make.leading.trailing.bottom.equalToSuperview()
        }
        tableView.delegate = self
        refresh()
        applySnapshot()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private dynamic func datePresentationChanged() {
        applySnapshot()
    }

    // MARK: - What the sidebar asks for

    func switchProject(to name: String?) {
        guard name != projectName else { return }
        projectName = name
        query = ""
        searchField.text = ""
        selectedID = nil
        guard isViewLoaded else { return }
        refresh()
        applySnapshot()
    }

    @objc dynamic func refresh() {
        guard isViewLoaded else { return }
        let next = runtime.summaries.filter { $0.projectName == projectName }
        let previous = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0.isPinned) })
        guard next != chats else { return }
        chats = next
        let pinChanged = chats.contains { chat in previous[chat.id].map { $0 != chat.isPinned } ?? false }
        applySnapshot(animatingDifferences: pinChanged ? (tableView.window != nil && !UIAccessibility.isReduceMotionEnabled) : nil)
    }

    /// Picks `summary` and brings its row into sight, revealing a hidden
    /// delegated child's ancestry and clearing a search that hides it.
    func select(_ summary: ChatSummary) {
        selectedID = summary.id
        guard isViewLoaded else { return }
        if !query.isEmpty {
            query = ""
            searchField.text = ""
        }
        chats = runtime.summaries.filter { $0.projectName == projectName }
        tree = SidebarTree(chats)
        expanded = tree.revealing(summary.id, in: expanded)
        saveExpansion()
        applySnapshot()
        guard let indexPath = dataSource.indexPath(for: .chat(summary.id)) else { return }
        if tableView.indexPathsForVisibleRows?.contains(indexPath) != true {
            tableView.scrollToRow(at: indexPath, at: .none, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    func pick(_ chat: ChatSummary?, picked: Bool = false) {
        selectedID = chat?.id
        dataSource.select(selectedID.map(SidebarTree.Item.chat))
        onSelect?(chat, picked)
    }

    private func startNewChat() {
        (parent as? SidebarController)?.startNewChat()
    }

    private func chat(_ id: UUID) -> ChatSummary? {
        chats.first { $0.id == id } ?? runtime.records[id]?.summary
    }

    private func chat(at indexPath: IndexPath) -> ChatSummary? {
        guard let id = dataSource.itemIdentifier(for: indexPath)?.chatID else { return nil }
        return chat(id)
    }

    private func toggle(_ item: SidebarTree.Item) {
        guard rows[item]?.node.expandable == true else { return }
        // Search temporarily reveals paths. Clear it before a manual collapse
        // and retain the visible expansion so that the requested node closes.
        if !query.isEmpty {
            expanded.formUnion(rows.values.filter(\.node.expanded).map(\.item.storageKey))
            query = ""
            searchField.text = ""
        }
        if !expanded.insert(item.storageKey).inserted { expanded.remove(item.storageKey) }
        saveExpansion()
        applySnapshot()
    }

    private func saveExpansion() {
        UserDefaults.standard.set(expanded.sorted(), forKey: Self.expansionKey)
    }

    private func applySnapshot(animatingDifferences: Bool? = nil) {
        guard isViewLoaded else { return }
        tree = SidebarTree(chats)
        // Search also matches a conversation's preview text; the tree knows
        // only titles, so tell it which chats matched by content.
        let extra: Set<UUID> = query.isEmpty ? [] : Set(chats.filter { chat in
            runtime.searchPreview(for: chat.id).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.map(\.id))
        let shown = tree.roots(query: query, extra: extra)
        let order = SidebarOrder.sections(of: shown)
        let promoted = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        let byID = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0) })
        rows = [:]
        func append(_ roots: [UUID]) -> [Row] {
            var result: [Row] = []
            for root in roots {
                for node in tree.rows(under: root, expanded: expanded, query: query, extra: extra) {
                    let summary: ChatSummary?
                    let title: String
                    switch node.item {
                    case let .chat(id):
                        summary = promoted[id] ?? byID[id] ?? tree.chats[id]
                        title = summary?.displayTitle ?? ""
                    case .group:
                        summary = nil
                        title = String(localized: "Delegated Chats")
                    }
                    let row = Row(item: node.item, node: node, summary: summary, title: title)
                    rows[node.item] = row
                    result.append(row)
                }
            }
            return result
        }
        // Keep .pinned in the snapshot so pinning animates as a move rather than a section fade.
        let sections: [(Section, [Row])] = [(.pinned, append(order.pinned))] + order.days.map { (.day($0.start), append($0.chats)) }
        if shown.isEmpty {
            let emptyView = query.isEmpty ? defaultEmptyView : searchEmptyView
            if tableView.backgroundView !== emptyView {
                tableView.backgroundView = emptyView
            }
            emptyView.isHidden = false
        } else {
            tableView.backgroundView?.isHidden = true
        }
        dataSource.update(sections, reconfigure: true, animatingDifferences: animatingDifferences) { [weak self] in
            self?.selectPicked()
        }
    }

    /// Keeps a collapsed selected child's nearest visible ancestor highlighted
    /// without changing which conversation is open.
    private func selectPicked() {
        guard let selectedID else { return }
        let candidates = [selectedID] + tree.ancestors(of: selectedID)
        if let indexPath = candidates.compactMap({ dataSource.indexPath(for: .chat($0)) }).first {
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        }
    }

    func delete(_ id: UUID, from origin: ChatDeletion.Origin, presenter: UIViewController? = nil) {
        guard let chat = runtime.records[id]?.summary else { return }
        guard let confirmation = ChatDeletion.confirmation(for: chat, from: origin) else { delete(id); return }
        let name = chat.displayTitle, isWorking = confirmation == .stopAndDelete
        (presenter ?? self).presentConfirmation(
            title: "Delete Conversation?",
            message: isWorking
                ? "“\(name)” is still working. It will be stopped, then deleted with its messages. This cannot be undone."
                : "“\(name)” and its messages will be deleted. This cannot be undone.",
            confirmTitle: isWorking ? "Stop and Delete" : "Delete", destructive: true,
        ) { [weak self] in self?.delete(id) }
    }

    @objc(apelin_delete:) private dynamic func delete(_ id: UUID) {
        Task {
            if runtime.records[id]?.summary.isWorking == true {
                try? await runtime.stop(id)
            }
            do {
                try await runtime.delete(id)
                if selectedID == id {
                    selectedID = nil
                }
                refresh()
                onDeleted?(id)
            } catch { presentNotice(title: "Unable to Delete Chat", message: error.readableMessage) }
        }
    }

    private static func title(for section: Section) -> String {
        guard case let .day(day) = section else { return String(localized: "Pinned") }
        let now = Date(), calendar = Calendar.current
        if calendar.isDateInToday(day) || calendar.isDateInYesterday(day) {
            return relativeDayFormatter.string(from: day)
        }
        if (calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day ?? .max) < 7 {
            return day.formatted(dayHeading.weekday(.wide))
        }
        return day.formatted(calendar.isDate(day, equalTo: now, toGranularity: .year) ? dayHeading.month(.abbreviated).day() : dayHeading.year().month(.abbreviated).day())
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        tableView.numberOfRows(inSection: section) == 0 ? .leastNormalMagnitude : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        tableView.numberOfRows(inSection: section) == 0 ? .leastNormalMagnitude : UITableView.automaticDimension
    }

    func tableView(_: UITableView, heightForRowAt _: IndexPath) -> CGFloat {
        max(48, UIFont.preferredFont(forTextStyle: .body).lineHeight + 24)
    }

    /// Categories expand in place; selecting a chat still opens it.
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        guard let id = item.chatID else {
            tableView.deselectRow(at: indexPath, animated: false)
            toggle(item)
            return
        }
        selectedID = id
        onSelect?(chat(id), true)
    }

    func tableView(_: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        chat(at: indexPath).map { chat in
            UISwipeActionsConfiguration(actions: ChatRowAction.leadingSwipe(for: chat).map { swipeAction($0, for: chat.id) })
        }
    }

    func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let chat = chat(at: indexPath) else { return UISwipeActionsConfiguration(actions: []) }
        let config = UISwipeActionsConfiguration(actions: ChatRowAction.trailingSwipe(for: chat).map { swipeAction($0, for: chat.id) })
        config.performsFirstActionWithFullSwipe = !chat.isWorking
        return config
    }

    func tableView(_: UITableView, didEndEditingRowAt _: IndexPath?) {
        selectPicked()
    }

    func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        guard let chat = chat(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: ChatRowAction.menu(for: chat).compactMap { self?.menuAction($0, for: chat.id) })
        }
    }

    private func perform(_ action: ChatRowAction, for id: UUID) {
        switch action {
        case .pin, .unpin:
            runtime.togglePin(id)
            refresh()
        case .stop:
            Task {
                do { try await runtime.stop(id) }
                catch { presentNotice(title: "Unable to Stop", message: error.readableMessage) }
            }
        case .delete:
            delete(id, from: .sidebarRow)
        }
    }

    private func swipeAction(_ action: ChatRowAction, for id: UUID) -> UIContextualAction {
        let meta = action.meta
        let item = UIContextualAction(style: action == .delete ? .destructive : .normal, title: meta.title) { [weak self] _, _, completion in
            completion(action != .delete)
            if action == .pin || action == .unpin {
                DispatchQueue.main.async { self?.perform(action, for: id) }
            } else {
                self?.perform(action, for: id)
            }
        }
        item.image = UIImage(systemName: meta.swipeSymbol)
        if let color = meta.color {
            item.backgroundColor = color
        }
        return item
    }

    private func menuAction(_ action: ChatRowAction, for id: UUID) -> UIAction {
        let meta = action.meta
        return UIAction(title: meta.title, image: UIImage(systemName: meta.symbol), attributes: action == .delete ? .destructive : []) { [weak self] _ in
            self?.perform(action, for: id)
        }
    }
}

private extension ChatRowAction {
    var meta: (title: String, symbol: String, swipeSymbol: String, color: UIColor?) {
        switch self {
        case .pin: (String(localized: "Pin"), "pin", "pin.fill", .systemOrange)
        case .unpin: (String(localized: "Unpin"), "pin.slash", "pin.slash.fill", .systemOrange)
        case .stop: (String(localized: "Stop"), "stop.fill", "stop.fill", .darkGray)
        case .delete: (String(localized: "Delete"), "trash", "trash.fill", nil)
        }
    }
}
