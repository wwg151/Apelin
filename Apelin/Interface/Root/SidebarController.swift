import SnapKit
import Then
import UIKit

/// The sidebar, laid out as Luros's is: three pages side by side —
/// Workspaces, Sessions, Files — with a way to make a project above them and
/// one group at the foot that opens Settings.
///
/// It owns what all three read: the projects, the one open, and the
/// conversations' runtime. A page is a child controller that reads nothing
/// else, so one can be rebuilt without the other two noticing.
final class SidebarController: UIViewController {
    /// The pages, in the order the tabs show them.
    enum Page: Int, CaseIterable {
        case workspaces
        case sessions
        case files

        var title: String.LocalizationValue {
            switch self {
            case .workspaces: "Workspaces"
            case .sessions: "Sessions"
            case .files: "Files"
            }
        }
    }

    var onSelect: ((ChatSummary?, _ picked: Bool) -> Void)?
    var onProjectsLoaded: (() -> Void)?
    var onSendPrompt: ((String) -> Void)?
    private(set) var hasLoadedProjects = false

    var runtime: ChatRuntime! {
        didSet { sessions.runtime = runtime }
    }

    private let workspacesPage = SidebarWorkspacesController()
    private let sessions = SidebarSessionsController()
    private let filesPage = SidebarFilesController()

    private var page: Page = .sessions {
        didSet {
            guard page != oldValue else { return }
            applyPage()
        }
    }

    private var projects: [ProjectSummary] = []
    private let projectMonitor = ProjectCatalogMonitor()

    /// The open workspace. Nil is General Chat, the conversations no project
    /// holds.
    private var project: ProjectSummary? {
        didSet {
            UserDefaults.standard.set(project?.name, forKey: "chat.selectedProject")
            guard oldValue?.name != project?.name else {
                workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
                filesPage.update(project: project)
                return
            }
            sessions.switchProject(to: project?.name)
            workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
            filesPage.update(project: project)
        }
    }

    private var selectedID: UUID?

    private lazy var tabs = UISegmentedControl(items: Page.allCases.map { String(localized: $0.title) }).then { control in
        control.selectedSegmentIndex = Page.sessions.rawValue
        control.selectedSegmentTintColor = UIColor.label.withAlphaComponent(0.14)
        control.addAction(
            UIAction { [weak self, weak control] _ in
                guard let self, let control else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                page = Page(rawValue: control.selectedSegmentIndex) ?? .sessions
            },
            for: .valueChanged,
        )
    }

    private lazy var newProjectButton = UIButton(configuration: {
        var config = UIButton.Configuration.plain()
        config.title = String(localized: "New Project")
        config.image = UIImage(systemName: "folder.badge.plus")
        config.imagePadding = 5
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        return config
    }(), primaryAction: UIAction { [weak self] _ in self?.openNewProject() })

    private let content = UIView()

    private lazy var settingsRow = SidebarFooterRow(
        symbol: "gearshape",
        title: String(localized: "Settings"),
    ) { [weak self] in
        guard let self else { return }
        presentPageAsFormSheet(SettingsViewController())
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .panelBackground
        addChild(workspacesPage)
        addChild(sessions)
        addChild(filesPage)
        for child in [workspacesPage as UIViewController, sessions, filesPage] {
            content.addSubview(child.view)
            child.view.snp.makeConstraints { $0.edges.equalToSuperview() }
            child.didMove(toParent: self)
        }

        view.addSubview(tabs)
        view.addSubview(newProjectButton)
        view.addSubview(content)
        view.addSubview(settingsRow)

        newProjectButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        newProjectButton.setContentHuggingPriority(.required, for: .horizontal)
        tabs.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(10)
            make.leading.equalTo(view).offset(16)
            make.height.equalTo(36)
            make.trailing.equalTo(newProjectButton.snp.leading).offset(-6)
        }
        newProjectButton.snp.makeConstraints { make in
            make.centerY.equalTo(tabs)
            make.trailing.equalTo(view).offset(-12)
            make.height.equalTo(36)
        }
        settingsRow.snp.makeConstraints { make in
            make.leading.trailing.equalTo(view).inset(16)
            make.bottom.equalTo(view.safeAreaLayoutGuide).inset(10)
        }
        content.snp.makeConstraints { make in
            make.top.equalTo(tabs.snp.bottom).offset(10)
            make.leading.trailing.equalTo(view)
            make.bottom.equalTo(settingsRow.snp.top).offset(-10)
        }

        workspacesPage.onPick = { [weak self] summary in
            guard let self else { return }
            switchWorkspace(to: summary)
            // Luros goes back to the conversations once a workspace is picked:
            // the list is what the reader came for.
            page = .sessions
        }
        workspacesPage.onCreate = { [weak self] in self?.openNewProject() }
        workspacesPage.onRename = { [weak self] summary in
            guard let self else { return }
            ProjectActions.rename(summary.name, from: self)
        }
        workspacesPage.onDelete = { [weak self] summary in
            self?.confirmDeleteWorkspace(summary)
        }

        sessions.onSelect = { [weak self] summary, picked in
            guard let self else { return }
            selectedID = summary?.id
            onSelect?(summary, picked)
        }
        sessions.onSendPrompt = { [weak self] text in self?.onSendPrompt?(text) }
        sessions.onDeleted = { [weak self] id in
            self?.recovered(from: id)
        }

        filesPage.onPresent = { [weak self] page in
            guard let self else { return }
            presentPageAsFormSheet(page)
        }

        projectMonitor.start()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(projectsChanged),
            name: .apelinProjectsChanged,
            object: nil,
        )
        applyPage()
        if let name = UserDefaults.standard.string(forKey: "chat.selectedProject"),
           let saved = projects.first(where: { $0.name == name })
        {
            project = saved
        }
        Task { await refreshProjects() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    private func applyPage() {
        tabs.selectedSegmentIndex = page.rawValue
        let shown: UIViewController = switch page {
        case .workspaces: workspacesPage
        case .sessions: sessions
        case .files: filesPage
        }
        for child in [workspacesPage as UIViewController, sessions, filesPage] {
            child.view.isHidden = child !== shown
        }
        if page == .files { filesPage.reload() }
        if page == .workspaces {
            workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
        }
    }

    // MARK: - What the root asks for

    /// Shows `summary`'s workspace with that conversation picked.
    func highlight(_ summary: ChatSummary) {
        page = .sessions
        guard selectedID != summary.id || project?.name != summary.projectName else { return }
        if project?.name != summary.projectName {
            project = summary.projectName.map { name in
                projects.first { $0.name == name } ?? ProjectSummary(name: name, kind: .workspace, displayName: name, projectID: nil)
            }
        }
        selectedID = summary.id
        sessions.select(summary)
    }

    /// Kept as the name Apelin's root calls.
    func select(_ summary: ChatSummary) {
        highlight(summary)
    }

    var selectedChat: ChatSummary? {
        selectedID.flatMap { runtime.records[$0]?.summary }
    }

    func recovered(from id: UUID) {
        guard selectedID == id else { return }
        let next = SidebarOrder.newest(sessions.summaries.filter { $0.id != id })
        selectedID = next?.id
        if let next { sessions.select(next) }
        onSelect?(next, false)
    }

    func refresh() {
        sessions.refresh()
        workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
        if page == .files { filesPage.reload() }
    }

    func startNewChat(picked: Bool = true) {
        let chat = runtime.newChat(project: project?.name, preferring: selectedID)
        selectedID = chat.id
        sessions.refresh()
        sessions.select(chat)
        page = .sessions
        onSelect?(chat, picked)
    }

    func delete(_ id: UUID, from origin: ChatDeletion.Origin, presenter: UIViewController? = nil) {
        sessions.delete(id, from: origin, presenter: presenter ?? self)
    }

    func openCreatedProject(_ project: ProjectSummary, firstPrompt: String? = nil) {
        ProjectSummary.invalidateCache()
        projects.removeAll { $0.name == project.name }
        projects.append(project)
        self.project = project
        startNewChat()
        if let firstPrompt {
            onSendPrompt?(firstPrompt)
        }
    }

    // MARK: - The workspaces

    private func switchWorkspace(to summary: ProjectSummary?) {
        guard summary?.name != project?.name else { return }
        project = summary
        // The workspace is opened on its most recent conversation, as the
        // project menu that used to switch them did.
        let newest = SidebarOrder.newest(sessions.summaries)
        selectedID = newest?.id
        if let newest { sessions.select(newest) }
        onSelect?(newest, false)
    }

    @objc private dynamic func projectsChanged() {
        Task { await refreshProjects(forceRefresh: true) }
    }

    private func refreshProjects(forceRefresh: Bool = false) async {
        do {
            projects = try await ProjectSummary.load(forceRefresh: forceRefresh)
            let deleted = await runtime.forgetDeletedProjects()
            CustomInstructionsUpkeep.removeGoneProjects()
            if let name = project?.name, deleted.contains(name) {
                switchWorkspace(to: nil)
            } else if let name = project?.name, let resolved = projects.first(where: { $0.name == name }),
                      resolved != project
            {
                project = resolved
            } else if let name = UserDefaults.standard.string(forKey: "chat.selectedProject"),
                      let saved = projects.first(where: { $0.name == name }), project == nil
            {
                project = saved
            }
            workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
            filesPage.update(project: project)
            if !hasLoadedProjects {
                hasLoadedProjects = true
                onProjectsLoaded?()
            }
        } catch { presentNotice(title: "Projects Unavailable", message: error.readableMessage) }
    }

    private func openNewProject() {
        let page = NewProjectController()
        page.onCreate = { [weak self] project, firstPrompt in
            self?.openCreatedProject(project, firstPrompt: firstPrompt)
        }
        presentPageAsFormSheet(page)
    }

    private func confirmDeleteWorkspace(_ summary: ProjectSummary) {
        presentConfirmation(
            title: "Delete Workspace?",
            message: "“\(summary.displayTitle)” and every conversation in it will be deleted. This cannot be undone.",
            confirmTitle: "Delete",
            destructive: true,
        ) { [weak self] in
            guard let self else { return }
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await runtime.deleteProject(summary.name)
                    projects.removeAll { $0.name == summary.name }
                    if project?.name == summary.name { switchWorkspace(to: nil) }
                    workspacesPage.update(projects: projects, current: project, chats: runtime?.summaries ?? [])
                    NotificationCenter.default.post(name: .apelinProjectsChanged, object: nil)
                } catch {
                    presentNotice(title: "Unable to Delete Workspace", message: error.readableMessage)
                }
            }
        }
    }
}
