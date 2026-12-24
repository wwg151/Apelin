import SnapKit
import Then
import UIKit

/// The first page of the sidebar, ported from Luros: the workspaces, newest
/// activity first, with the way to make another above the list.
///
/// General Chat is here too, last: Apelin keeps conversations no project
/// holds, so there is somewhere to open them.
final class SidebarWorkspacesController: UIViewController {
    /// What a tap picks: a project, or nil for General Chat.
    var onPick: ((ProjectSummary?) -> Void)?
    var onCreate: (() -> Void)?
    @objc dynamic var onRefresh: (() -> Void)?
    var onRename: ((ProjectSummary) -> Void)?
    var onDelete: ((ProjectSummary) -> Void)?

    private struct Row: Equatable {
        let id: String
        let title: String
        let subtitle: String
        let running: Int
        var project: ProjectSummary? = nil
    }

    private static let generalID = "\u{0}general"
    private var projects: [ProjectSummary] = []
    private var current: ProjectSummary?
    private var chats: [ChatSummary] = []

    @objc private dynamic lazy var refreshButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "Refresh")
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.image = UIImage(systemName: "arrow.clockwise")
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        let button = UIButton(configuration: configuration)
        button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .subheadline)
        button.accessibilityLabel = String(localized: "Refresh Workspaces")
        button.addAction(UIAction { [weak self] _ in self?.onRefresh?() }, for: .touchUpInside)
        return button
    }()

    private lazy var newButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "New Project")
        configuration.image = UIImage(systemName: "plus")
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        let button = UIButton(configuration: configuration)
        button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .subheadline)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in self?.onCreate?() }, for: .touchUpInside)
        return button
    }()

    private let tableView = FirstFillTableView(frame: .zero, style: .insetGrouped).then {
        $0.backgroundColor = .clear
        $0.register(UITableViewCell.self, forCellReuseIdentifier: "workspace")
        $0.selectionFollowsFocus = false
    }

    private lazy var dataSource = TableDataSource<Int, String, Row>(tableView: tableView, identifier: \.id) { [weak self] table, indexPath, row in
        let cell = table.dequeueReusableCell(withIdentifier: "workspace", for: indexPath)
        self?.configure(cell, with: row)
        return cell
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(refreshButton)
        view.addSubview(newButton)
        view.addSubview(tableView)
        refreshButton.snp.makeConstraints { make in
            make.top.equalToSuperview()
            make.leading.equalToSuperview().offset(16)
            make.trailing.lessThanOrEqualTo(newButton.snp.leading).offset(-4)
            make.width.greaterThanOrEqualTo(44)
            make.height.greaterThanOrEqualTo(44)
        }
        newButton.snp.makeConstraints { make in
            make.top.bottom.equalTo(refreshButton)
            make.trailing.equalToSuperview().offset(-16)
        }
        tableView.delegate = self
        tableView.snp.makeConstraints { make in
            make.top.equalTo(newButton.snp.bottom).offset(4)
            make.leading.trailing.bottom.equalToSuperview()
        }
        applySnapshot()
    }

    @objc dynamic func setRefreshing(_ refreshing: Bool) {
        refreshButton.isEnabled = !refreshing
        refreshButton.configuration?.showsActivityIndicator = refreshing
    }

    /// The three things the page draws, as the sidebar works them out.
    func update(projects: [ProjectSummary], current: ProjectSummary?, chats: [ChatSummary]) {
        let changedProjects = self.projects != projects
        let changedCurrent = self.current?.name != current?.name
        let changedChats = self.chats != chats
        self.projects = projects
        self.current = current
        self.chats = chats
        guard isViewLoaded else { return }
        let isEmpty = dataSource.snapshot().itemIdentifiers.isEmpty
        guard changedProjects || changedCurrent || changedChats || isEmpty else { return }
        applySnapshot()
    }

    private func rows() -> [Row] {
        var latest: [String: Date] = [:]
        for chat in chats {
            guard let name = chat.projectName else { continue }
            latest[name] = max(latest[name] ?? .distantPast, chat.lastInteraction)
        }
        let sorted = projects.sorted { left, right in
            let leftTime = latest[left.name] ?? .distantPast
            let rightTime = latest[right.name] ?? .distantPast
            if leftTime != rightTime { return leftTime > rightTime }
            return left.displayTitle.localizedStandardCompare(right.displayTitle) == .orderedAscending
        }
        let general = Row(
            id: Self.generalID,
            title: String(localized: "General Chat"),
            subtitle: String(localized: "Conversations outside any workspace"),
            running: 0,
        )
        return [general] + sorted.map { project in
            Row(
                id: project.name,
                title: project.displayTitle,
                subtitle: "projects/\(project.name)",
                running: chats.count { $0.projectName == project.name && $0.isWorking },
                project: project,
            )
        }
    }

    private func applySnapshot() {
        dataSource.update([(0, rows())], reconfigure: true, animatingDifferences: false) { [weak self] in
            self?.selectCurrent()
        }
    }

    private func selectCurrent() {
        dataSource.select(current?.name ?? Self.generalID)
    }

    private func configure(_ cell: UITableViewCell, with row: Row) {
        var content = UIListContentConfiguration.subtitleCell()
        content.imageProperties.maximumSize = CGSize(width: 28, height: 28)
        content.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 28)
        content.imageProperties.cornerRadius = 7
        content.text = row.title
        content.secondaryText = row.subtitle
        content.textProperties.font = UIFont.preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.font = UIFont.preferredFont(forTextStyle: .footnote)
        content.secondaryTextProperties.color = .secondaryLabel
        if row.id == Self.generalID {
            content.image = UIImage(systemName: "bubble.left.and.bubble.right")
            content.imageProperties.tintColor = .secondaryLabel
        } else if let project = row.project {
            content.image = ProjectIcon.image(for: project)
        }
        cell.contentConfiguration = content
        cell.accessoryView = runningChip(row.running)
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = row.title
        cell.accessibilityValue = [
            row.subtitle,
            row.running > 0 ? String(localized: "\(row.running) working") : nil,
        ].compactMap { $0 }.joined(separator: ", ")
        cell.accessibilityTraits = .button
        cell.configurationUpdateHandler = { cell, state in
            var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
            background.backgroundColor = state.isSelected || state.isHighlighted
                ? UIColor(light: UIColor.black.withAlphaComponent(0.1), dark: UIColor.white.withAlphaComponent(0.1))
                : background.backgroundColor
            cell.backgroundConfiguration = background
        }
    }

    /// How many of the workspace's conversations are working, as Luros's chip says.
    private func runningChip(_ count: Int) -> UIView? {
        guard count > 0 else { return nil }
        let label = UILabel()
        label.text = "\(count)"
        label.font = UIFont.preferredFont(forTextStyle: .caption1)
        label.textColor = .label
        label.textAlignment = .center
        label.sizeToFit()
        let height = max(22, ceil(label.bounds.height) + 4)
        let width = max(height, ceil(label.bounds.width) + 14)
        let capsule = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        capsule.backgroundColor = .tertiarySystemFill
        capsule.layer.cornerRadius = height / 2
        capsule.layer.cornerCurve = .continuous
        label.frame = capsule.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        capsule.addSubview(label)
        capsule.isAccessibilityElement = true
        capsule.accessibilityLabel = String(localized: "\(count) working")
        return capsule
    }

    private func project(for id: String) -> ProjectSummary? {
        guard id != Self.generalID else { return nil }
        return projects.first { $0.name == id }
    }
}

extension SidebarWorkspacesController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let id = dataSource.itemIdentifier(for: indexPath) ?? Self.generalID
        onPick?(project(for: id))
    }

    func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let summary = project(for: id) else {
            return UISwipeActionsConfiguration(actions: [])
        }
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            completion(false)
            self?.onDelete?(summary)
        }
        delete.image = UIImage(systemName: "trash.fill")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let summary = project(for: id) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Rename…"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.onRename?(summary)
                },
                UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.onDelete?(summary)
                },
            ])
        }
    }
}
