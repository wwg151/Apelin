import ApelinProtocol
import UIKit

extension AgentModelGroup {
    var strategyTitle: String {
        strategy == .fallback ? String(localized: "Fallback") : String(localized: "Round Robin")
    }

    var summaryText: String {
        ([strategyTitle] + members.map { $0.provider.displayName + " / " + $0.model }).joined(separator: " → ")
    }
}

final class ModelGroupsController: TableController {
    init() { super.init(style: .insetGrouped) }

    private var groups: [AgentModelGroup] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Model Groups")
        let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in
            self?.edit(AgentModelGroup(name: "", members: []))
        })
        add.accessibilityLabel = String(localized: "New Model Group")
        navigationItem.rightBarButtonItems = [add, editButtonItem]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        groups = ModelGroupStore.groups
        tableView.reloadData()
        editButtonItem.isEnabled = !groups.isEmpty
    }

    private func edit(_ group: AgentModelGroup) {
        let editor = ModelGroupEditor(group: group)
        editor.didSave = { [weak self] in self?.reload() }
        let nav = UINavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .formSheet
        nav.isModalInPresentation = true
        present(nav, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let group = groups[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = group.name
        content.secondaryText = group.summaryText
        content.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        if group.id == ModelGroupStore.selected?.id { cell.accessibilityTraits.insert(.selected) }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        edit(groups[indexPath.row])
    }

    private func persist(_ update: (inout [AgentModelGroup]) -> Void) {
        do {
            try ModelGroupStore.change(update)
            groups = ModelGroupStore.groups
        } catch {
            reload()
            presentNotice(title: "Unable to Save Model Groups", message: error.readableMessage)
        }
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let id = groups[source.row].id
        persist { list in
            guard let from = list.firstIndex(where: { $0.id == id }) else { return }
            let group = list.remove(at: from)
            list.insert(group, at: min(destination.row, list.count))
        }
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let id = groups[indexPath.row].id
        persist { $0.removeAll { $0.id == id } }
        if groups.isEmpty { setEditing(false, animated: false) }
        reload()
    }
}

private final class ModelGroupEditor: TableController {
    private var group: AgentModelGroup
    private let nameField = UITextField()
    private var choices: [WorkflowModel] = []
    private var labels: [AgentProvider: String] = [:]
    private var loader: Task<Void, Never>?
    var didSave: (() -> Void)?

    init(group: AgentModelGroup) {
        self.group = group
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    deinit { loader?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = group.name.isEmpty ? String(localized: "New Model Group") : group.name
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.save() })
        nameField.text = group.name
        nameField.placeholder = String(localized: "Group Name")
        nameField.accessibilityLabel = nameField.placeholder
        nameField.clearButtonMode = .whileEditing
        nameField.addAction(UIAction { [weak self] _ in self?.validate() }, for: .editingChanged)
        tableView.allowsSelectionDuringEditing = true
        tableView.keyboardDismissMode = .onDrag
        setEditing(true, animated: false)
        validate()
        loader = Task { [weak self] in
            do {
                let listed = try await AccountCatalogCache.shared.accounts()
                guard let self, !Task.isCancelled else { return }
                for account in EnabledModels.accounts(from: listed) {
                    labels[account.provider] = AccountNames.groupTitle(for: account)
                    choices += (account.models ?? []).map { WorkflowModel(provider: account.provider, model: $0) }
                }
                refreshMembers()
            } catch { self?.presentNotice(title: "Models Unavailable", message: error.readableMessage) }
        }
    }

    private func validate() {
        group.name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        navigationItem.rightBarButtonItem?.isEnabled = !group.name.isEmpty && !group.members.isEmpty
    }

    private func save() {
        validate()
        guard !group.name.isEmpty, !group.members.isEmpty else { return }
        do {
            try ModelGroupStore.change { list in
                if let index = list.firstIndex(where: { $0.id == group.id }) { list[index] = group }
                else { list.append(group) }
            }
            didSave?()
            dismiss(animated: true)
        } catch { presentNotice(title: "Unable to Save Model Groups", message: error.readableMessage) }
    }

    private var available: [WorkflowModel] { choices.filter { !group.members.contains($0) } }

    private func refreshMembers() {
        validate()
        tableView.reloadSections(IndexSet(integersIn: 1 ... 2), with: .none)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: 3
        case 1: group.members.count
        default: available.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: String(localized: "Members")
        case 2: String(localized: "Available Models")
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 { return String(localized: "Drag to reorder. Tap a model below to add it.") }
        if section == 2, choices.isEmpty { return String(localized: "Models Unavailable") }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        if indexPath.section == 0, indexPath.row == 0 {
            cell.selectionStyle = .none
            nameField.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(nameField)
            let margins = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                nameField.leadingAnchor.constraint(equalTo: margins.leadingAnchor), nameField.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
                nameField.topAnchor.constraint(equalTo: margins.topAnchor), nameField.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
                nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            ])
            return cell
        }
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            let strategy = indexPath.row == 1
            content.text = strategy ? String(localized: "Strategy") : String(localized: "Fallback Policy")
            content.secondaryText = strategy ? group.strategyTitle : (group.fallbackPolicy == .always ? String(localized: "Always") : String(localized: "Default"))
            content.image = UIImage(systemName: "arrow.left.arrow.right")
            cell.accessibilityTraits.insert(.button)
        } else {
            let member = indexPath.section == 1 ? group.members[indexPath.row] : available[indexPath.row]
            content.text = member.model
            content.secondaryText = labels[member.provider] ?? member.provider.displayName
            if indexPath.section == 2 {
                content.image = UIImage(systemName: "plus.circle")
                cell.accessibilityTraits.insert(.button)
            } else { cell.selectionStyle = .none }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 2 {
            let member = available[indexPath.row]
            group.members.append(member)
            refreshMembers()
        } else if indexPath.section == 0, indexPath.row > 0 {
            if indexPath.row == 1 { group.strategy = group.strategy == .fallback ? .roundRobin : .fallback }
            else { group.fallbackPolicy = group.fallbackPolicy == .default ? .always : .default }
            tableView.reloadRows(at: [indexPath], with: .none)
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 }
    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        proposed.section == 1 ? proposed : source
    }
    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let member = group.members.remove(at: source.row)
        group.members.insert(member, at: destination.row)
    }
    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard indexPath.section == 1, editingStyle == .delete else { return }
        group.members.remove(at: indexPath.row)
        refreshMembers()
    }
}
