import ApelinCore
import UIKit

final class SettingsViewController: FormTableController {
    @objc private dynamic var memorySummary: String?
    private var loader: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Settings")
        navigationItem.backButtonDisplayMode = .minimal
        navigationItem.rightBarButtonItem = .moreMenu([
            UIAction(title: String(localized: "Open Onboarding"), image: UIImage(systemName: "hand.wave")) { [weak self] _ in self?.openOnboarding() },
            UIAction(title: String(localized: "Report a Problem"), image: UIImage(systemName: "exclamationmark.bubble")) { _ in Self.reportProblem() },
        ])
        updateRows()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        formDataSource.beginLoad()
        updateRows()
        loadMemorySummary()
    }

    @objc private dynamic func updateRows() {
        func link(_ id: String, _ icon: String, _ title: String, detail: String? = nil, showsSettingsBackTitle: Bool = false, _ make: @escaping () -> UIViewController) -> FormRow {
            .value(id, title: title, detail: detail, systemImage: icon, tint: .tintColor, imageMaxSize: 23, reserveImageSize: true, accessory: .disclosureIndicator, onSelect: { [weak self] in
                guard let self else { return }
                navigationItem.backButtonDisplayMode = showsSettingsBackTitle ? .default : .minimal
                navigationController?.pushViewController(make(), animated: true)
            })
        }
        apply([
            FormSection("chat", rows: [
                link("preferences", "slider.horizontal.3", String(localized: "Preferences")) { PreferencesController() },
            ]),
            FormSection("agent", header: String(localized: "Agent"), rows: [
                link("modelProviders", "cpu", String(localized: "Model Providers")) { ModelProvidersController() },
                link("modelGroups", "square.stack.3d.up", String(localized: "Model Groups")) { ModelGroupsController() },
                link("permissionMode", "lock.shield", String(localized: "Permission Mode"), detail: AgentPermissions.title(for: AgentPermissions.mode)) { PermissionModeController() },
                link("devicePasscode", "lock.rectangle", String(localized: "Device Passcode")) { DevicePasscodeController() },
                link("instructions", "doc.text", String(localized: "Custom Instructions")) { InstructionsEditorController(scope: .allChats) },
                link("memories", "brain", String(localized: "Memories"), detail: memorySummary) { MemoriesController() },
                link("skills", "wand.and.stars", String(localized: "Skills")) { SkillsController() },
            ]),
            FormSection("environment", header: String(localized: "Environment"), rows: [
                link("toolchain", "hammer", String(localized: "Toolchains")) { ToolchainController() },
                link("sdks", "shippingbox", String(localized: "SDKs")) { SDKListController() },
                link("templates", "rectangle.3.group", String(localized: "Templates")) { TemplatesController() },
            ]),
            FormSection("other", header: String(localized: "Other"), rows: [
                link("storage", "internaldrive", String(localized: "Storage")) { StorageController() },
                link("git", "arrow.triangle.branch", String(localized: "Git")) { GitSettingsController() },
                link("clawBot", "bubble.left.and.bubble.right", String(localized: "ClawBot"), showsSettingsBackTitle: true) { ChannelController() },
            ]),
            FormSection("about", header: String(localized: "About"), rows: [
                .value("version", title: String(localized: "Version"), detail: Bundle.main.apelinVersion, systemImage: "info.circle"),
                link("licenses", "doc.plaintext", String(localized: "Open Source Licenses")) { LicensesViewController() },
                link("logs", "list.bullet.rectangle", String(localized: "Logs")) { LogsController() },
            ]),
        ])
    }

    @objc private dynamic func loadMemorySummary() {
        loader?.cancel()
        let store = MemoryStore(root: DataFolder.app.root)
        loader = Task { [weak self] in
            let count = await Task.detached { try? store.read().records.count }.value
            guard !Task.isCancelled, let self else { return }
            memorySummary = count?.formatted()
            updateRows()
        }
    }

    @objc dynamic static func presentGit(from presenter: UIViewController) {
        let settings = SettingsViewController()
        // Git's Back button uses the title and backButtonDisplayMode configured during load.
        settings.loadViewIfNeeded()
        presenter.presentPageAsFormSheet(settings, openedAt: GitSettingsController())
    }

    @objc private dynamic func openOnboarding() {
        guard let root = view.window?.rootViewController as? RootInterfaceController else { return }
        navigationController?.dismiss(animated: true) { [weak root] in root?.presentWelcome() }
    }

    @objc private dynamic static func reportProblem() {
        guard let url = URL(string: "https://github.com/owngoal-dev/Apelin/issues/new") else { return }
        UIApplication.shared.open(url)
    }
}
