import ApelinCore
import ApelinProtocol
import Then
import UIKit
import UniformTypeIdentifiers

/// The first step of distributing a project. The release packages builds
/// already made of its current version, roothide and rootless, come first
/// (`DistributionPackages`), each Built, Shared or Published: selected ones
/// are published together in one commit, or as one GitHub Release of the
/// project's repository, and can be removed from the repository they were
/// published to (`distributionWithdraw`); any one is shared from its row, as
/// its build made it, so a version already packaged needs no second build.
/// Below them, pick one or both targets, see what the package should not
/// carry yet, then build on its own page (`DistributionBuildController`).
/// What the check finds is advice: Build still goes ahead after a
/// confirmation, and Ask Agent to Prepare hands the work to the project's
/// conversation. What stops the build — an error the check finds, such as a
/// workspace script that is not in the project — is listed and Build waits
/// for it to be fixed. A workspace is built by its own script, whose package
/// is checked once it is written, and its release packages are listed
/// whatever their version. A project with no build description or script
/// (`ProjectBuildMethod`) has nothing to package: the page says so and offers
/// no target.
@MainActor
final class ProjectDistributionController: FormTableController {
    private enum CheckState {
        case loading(visible: Bool), ready(blockers: [ProjectDiagnostic], issues: [ProjectDiagnostic]), failed(String)

        var isChecking: Bool {
            if case .loading = self {
                true
            } else {
                false
            }
        }

        var blockers: [ProjectDiagnostic] {
            if case let .ready(b, _) = self {
                b
            } else {
                []
            }
        }

        var issues: [ProjectDiagnostic] {
            if case let .ready(_, i) = self {
                i
            } else {
                []
            }
        }
    }

    private let projectName: String
    private let onPrepare: ((String) -> Void)?
    @objc private dynamic var displayName: String?
    private var selectedTargets: Set<BuildBootstrap> = [.roothide]
    private var issuesByTarget: [BuildBootstrap: [ProjectDiagnostic]] = [:]
    /// Nil until the manifest is read; one that cannot build takes the
    /// targets away.
    private var method: ProjectBuildMethod?
    private var checkState: CheckState = .loading(visible: false)
    private var loadingDelay, check, packageReader: Task<Void, Never>?
    /// Available release builds, newest first; selection names artifacts.
    private var packages: [DistributionPackage] = []
    @objc private dynamic var selectedPackages: Set<String> = []
    private var manifestPackageID: String?
    private var iconPackageID: String? {
        if let manifestPackageID { return manifestPackageID }
        let ids = Set(packages.map(\.packageID))
        return method == .script && ids.count == 1 ? ids.first : nil
    }
    private var iconData: Data?
    private func refreshIcon() {
        iconData = (try? DistributionIconFile.read(projectName: projectName, packageID: iconPackageID))?.data
    }
    private var repositoryLookup: Task<DistributionRepository?, Error>?
    private var isRemovingPackages = false
    private var removalSelection: Set<String> = []
    private var buildButton: UIBarButtonItem!
    private var moreButton: UIBarButtonItem!
    private var removalButton: UIBarButtonItem!
    /// While a package is read back to be shared or published.
    @objc private dynamic var isPreparingPackage = false
    @objc private dynamic var hasAppeared = false

    init(projectName: String, onPrepare: ((String) -> Void)? = nil) {
        self.projectName = projectName
        self.onPrepare = onPrepare
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Distribute Project")
        buildButton = UIBarButtonItem(
            title: String(localized: "Build"),
            primaryAction: UIAction { [weak self] _ in self?.build() },
        )
        moreButton = UIBarButtonItem.moreMenu(label: String(localized: "More"), [
            UIAction(title: String(localized: "Withdraw from Repository…"), image: UIImage(systemName: "arrow.uturn.backward"), attributes: .destructive) { [weak self] _ in
                self?.navigationController?.pushViewController(DistributionWithdrawalController(), animated: true)
            },
            UIAction(title: String(localized: "Batch Remove…"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.setRemovalMode(true)
            },
        ])
        removalButton = UIBarButtonItem(title: nil, primaryAction: UIAction { [weak self] _ in self?.confirmRemoval() })
        removalButton.tintColor = .systemRed
        updateRows()
        refreshCheck()
        Task { [weak self] in
            guard let self else { return }
            displayName = await (try? ProjectSummary.load())?.first { $0.name == self.projectName }?.displayTitle
            updateRows()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        repositoryLookup = Task { try await ApelinService.app.distributionRepositoryList(repositories: false).linked }
        refreshIcon()
        updateRows()
        if hasAppeared {
            refreshCheck()
        }
        if !isPreparingPackage { refreshPackages() }
        hasAppeared = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isRemovingPackages { navigationController?.setToolbarHidden(true, animated: animated) }
    }

    @objc private dynamic func updateRows() {
        let canBuild = method?.canBuild ?? true
        let removing = isRemovingPackages
        var projectRows: [FormRow] = [.value("project", title: String(localized: "Project"), detail: displayName ?? projectName)]
        if let iconData, !removing {
            let image = UIImage(data: iconData)
            projectRows.append(.value(
                "icon", title: String(localized: "Package Icon"), detail: "256 × 256 PNG",
                image: image.map { .rendered($0, id: "icon-\(iconData.count)-\(iconData.hashValue)") } ?? .system("photo"),
                imageMaxSize: 40, accessory: .disclosureIndicator,
                a11y: FormAccessibility(
                    label: String(localized: "Package Icon"), value: "256 × 256 PNG", traits: .button, isElement: true,
                ),
                onSelect: { [weak self] in self?.openIcon() },
            ))
        }
        var sections = [FormSection("project", rows: projectRows)]
        let listed = packages
        if !listed.isEmpty {
            let canPublish = !isPreparingPackage && listed.contains { selectedPackages.contains($0.artifactID) }
            let packageRows = listed.map { package -> FormRow in
                let rowID = "pkg.\(package.artifactID)"
                let isSelected = removing ? removalSelection.contains(package.artifactID) : selectedPackages.contains(package.artifactID)
                let stateTitle = package.state.title
                let target = package.bootstrap
                let date = package.createdAt.formatted(date: .numeric, time: .standard)
                let showsShare = !removing && !isPreparingPackage
                let rowAnchor: (UIViewController) -> UIView? = { controller in
                    guard let self = controller as? ProjectDistributionController else { return nil }
                    return self.formDataSource.indexPath(for: rowID).flatMap(self.tableView.cellForRow(at:)) ?? self.tableView
                }
                return .value(
                    rowID,
                    title: "\(target.rawValue), \(package.version), \(stateTitle)",
                    detail: date,
                    style: .stacked,
                    systemImage: isSelected ? "checkmark.circle.fill" : "circle",
                    tint: isSelected ? .tintColor : .tertiaryLabel,
                    detailColor: .secondaryLabel,
                    accessoryView: showsShare ? { [weak self] in
                        let button = UIButton(type: .system)
                        button.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
                        button.accessibilityLabel = String(localized: "Share Package")
                        button.sizeToFit()
                        button.addAction(UIAction { [weak self, weak button] _ in
                            guard let self, let button else { return }
                            share(package.artifactID, from: button)
                        }, for: .touchUpInside)
                        return button
                    } : nil,
                    a11y: FormAccessibility(
                        label: "\(target.rawValue), \(package.packageID), \(package.version), \(date)", value: stateTitle,
                        traits: isSelected ? [.button, .selected] : .button, isElement: true,
                        customActions: showsShare ? [FormA11yAction(name: String(localized: "Share Package")) { [weak self] in
                            guard let self, let anchor = rowAnchor(self) else { return false }
                            share(package.artifactID, from: anchor)
                            return true
                        }] : [],
                    ),
                    swipe: removing || isPreparingPackage ? nil : { [weak self] in self?.removeSwipeConfiguration(for: package) },
                    onSelect: { [weak self] in self?.selectPackage(package) },
                )
            }
            let footer = removing
                ? String(localized: "Select the local packages to remove.")
                : String(localized: "Publish the selected packages together to your package repository or as a GitHub release, or share one. Each is the file its build made, unchanged.")
            let actions: [FormRow] = removing ? [] : [
                .action("publish", title: String(localized: "Publish to Repository"), enabled: canPublish) { [weak self] in self?.publish() },
                .action("release", title: String(localized: "Publish to GitHub Release"), enabled: canPublish) { [weak self] in self?.publishRelease() },
            ]
            sections.append(FormSection("packages", header: String(localized: "Packages"), footer: footer, rows: packageRows + actions))
        }
        if canBuild, !removing {
            sections.append(FormSection(
                "target", header: String(localized: "Target"),
                footer: String(localized: "Choose one or both targets, then tap “Build”. Selected targets build in order: roothide, then rootless."),
                rows: BuildBootstrap.allCases.map { target in
                    .checkmark("target.\(target.rawValue)", title: target.rawValue, selected: selectedTargets.contains(target)) { [weak self] in
                        guard let self, !isPreparingPackage else { return }
                        if selectedTargets.remove(target) == nil {
                            selectedTargets.insert(target)
                        }
                        refreshCheck()
                    }
                },
            ))
        }
        let readiness = removing ? [] : readinessRows()
        if !readiness.isEmpty {
            let footer: String? = !checkState.blockers.isEmpty ? String(localized: "Fix these before building.")
                : !checkState.issues.isEmpty ? String(localized: "These are suggestions. You can still build the package.") : nil
            sections.append(FormSection("readiness", header: String(localized: "Before Distributing"), footer: footer, rows: readiness))
        }
        apply(sections)
        if case let .ready(blockers, _) = checkState {
            buildButton.isEnabled = canBuild && blockers.isEmpty && !isPreparingPackage && !selectedTargets.isEmpty
        } else {
            buildButton.isEnabled = false
        }
        updateRemovalControls()
    }

    private func readinessRows() -> [FormRow] {
        if let blocker = method?.blocker {
            return [.value("unavailable", title: blocker, style: .stacked, textColor: .secondaryLabel, textLines: 0)]
        }
        switch checkState {
        case .loading(visible: false): return []
        case .loading(visible: true):
            let text = String(localized: "Checking…")
            return [.value("checking", title: text, style: .stacked, spinner: true, a11y: FormAccessibility(label: text, traits: .staticText, isElement: true))]
        case let .failed(message):
            return [.value("unavailable", title: message, style: .stacked, textColor: .secondaryLabel, textLines: 0)]
        case let .ready(blockers, issues) where blockers.isEmpty && issues.isEmpty:
            return [.value(
                "ready", title: String(localized: "Ready to distribute"),
                detail: method == .script ? String(localized: "The package is checked after the build script writes it.") : nil,
                style: .explanatory, systemImage: "checkmark.seal.fill", tint: .systemGreen, detailColor: .secondaryLabel,
            )]
        case let .ready(blockers, issues):
            var rows = blockers.enumerated().map {
                FormRow.value("blocker.\($0)", title: $1.message, style: .stacked, systemImage: "xmark.octagon.fill", tint: .systemRed, textLines: 0)
            }
            let labelled = BuildBootstrap.allCases.flatMap { target in
                (issuesByTarget[target] ?? []).map { (target, $0) }
            }
            if labelled.isEmpty {
                rows += issues.enumerated().map { DistributionAdvice.issueRow(id: "issue.\($0)", diagnostic: $1) }
            } else {
                rows += labelled.enumerated().map { index, pair in
                    let (target, issue) = pair
                    let advice = DistributionAdvice.advice(for: issue)
                    return .value(
                        "issue.\(index)", title: DistributionAdvice.title(of: issue),
                        detail: selectedTargets.count > 1 ? [target.rawValue, advice].compactMap(\.self).joined(separator: ": ") : advice,
                        style: .explanatory, systemImage: "exclamationmark.triangle.fill", tint: .systemOrange,
                        detailColor: .secondaryLabel, textLines: 0, detailLines: 0,
                    )
                }
            }
            if onPrepare != nil {
                rows.append(.action("prepare", title: String(localized: "Ask Agent to Prepare")) { [weak self] in self?.prepare() })
            }
            return rows
        }
    }

    @objc private dynamic func refreshCheck() {
        check?.cancel()
        loadingDelay?.cancel()
        checkState = .loading(visible: false)
        updateRows()
        loadingDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, !Task.isCancelled, checkState.isChecking else { return }
            checkState = .loading(visible: true)
            updateRows()
        }
        let targets = BuildBootstrap.allCases.filter { selectedTargets.contains($0) }
        check = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    loadingDelay?.cancel()
                    updateRows()
                }
            }
            do {
                let project = try await DistributionProject.resolve(named: projectName)
                guard !Task.isCancelled else { return }
                method = project.method
                manifestPackageID = project.package?.id
                refreshIcon()
                updateRows()
                guard project.method.canBuild else {
                    issuesByTarget = [:]
                    checkState = .ready(blockers: [], issues: [])
                    return
                }
                var checkedBlockers: [ProjectDiagnostic] = []
                var checkedIssues: [ProjectDiagnostic] = []
                var perTarget: [BuildBootstrap: [ProjectDiagnostic]] = [:]
                for target in targets {
                    let response = try await ApelinService.app.projectCheck(
                        projectID: project.id,
                        purpose: .distribution,
                        bootstrap: target,
                    )
                    try Task.checkCancellation()
                    let errors = response.diagnostics.filter { $0.severity == .error }
                    let warnings = response.diagnostics.filter {
                        $0.code.hasPrefix("distribution.") && $0.severity != .error
                    }
                    perTarget[target] = warnings
                    checkedBlockers += errors.map { diagnostic in
                        var diagnostic = diagnostic
                        if targets.count > 1 { diagnostic.message = "\(target.rawValue): \(diagnostic.message)" }
                        return diagnostic
                    }
                    checkedIssues += warnings
                }
                guard !Task.isCancelled else { return }
                issuesByTarget = perTarget
                checkState = .ready(blockers: checkedBlockers, issues: checkedIssues)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    checkState = .failed(error.readableMessage)
                }
            }
        }
    }

    // MARK: - Packages

    /// Available release history, and whether the linked repository holds
    /// the exact bytes of each artifact.
    @objc private dynamic func refreshPackages() {
        packageReader?.cancel()
        formDataSource.beginLoad()
        packageReader = Task { [weak self] in
            guard let self else { return }
            var found: [DistributionPackage] = []
            if let project = try? await DistributionProject.resolve(named: projectName), project.method.canBuild {
                // the link needs no network; a failure leaves every package unpublished
                let linked = try? await repositoryLookup?.value
                found = await DistributionPackages.history(
                    projectID: project.id,
                    package: project.package,
                    isWorkspace: project.method == .script,
                    repository: linked,
                )
            }
            guard !Task.isCancelled else { return }
            show(found)
        }
    }

    /// Preserve explicit choices while refreshing, without selecting new
    /// artifacts on the reader's behalf. At most one per architecture.
    private func show(_ found: [DistributionPackage]) {
        var architectures: Set<String> = []
        selectedPackages = Set(found.filter { package in
            selectedPackages.contains(package.artifactID)
                && architectures.insert(package.architecture).inserted
        }.map(\.artifactID))
        packages = found
        if method == .script { refreshIcon() }
        removalSelection.formIntersection(Set(found.map(\.artifactID)))
        updateRows()
    }

    private func selectPackage(_ package: DistributionPackage) {
        guard !isPreparingPackage else { return }
        if isRemovingPackages {
            if removalSelection.remove(package.artifactID) == nil { removalSelection.insert(package.artifactID) }
            updateRows()
            return
        }
        if selectedPackages.remove(package.artifactID) == nil {
            let sameArchitecture = Set(packages.filter { $0.architecture == package.architecture }.map(\.artifactID))
            selectedPackages.subtract(sameArchitecture)
            selectedPackages.insert(package.artifactID)
        }
        updateRows()
    }

    private func removeSwipeConfiguration(for package: DistributionPackage) -> UISwipeActionsConfiguration? {
        guard !isPreparingPackage, !isRemovingPackages else { return nil }
        let remove = UIContextualAction(style: .destructive, title: String(localized: "Remove")) { [weak self] _, _, complete in
            guard let self, !isPreparingPackage else { complete(false); return }
            isPreparingPackage = true
            packageReader?.cancel()
            updateRows()
            Task { [weak self] in
                guard let self else { complete(false); return }
                do {
                    try await DistributionPackages.remove(package)
                    selectedPackages.remove(package.artifactID)
                    packages.removeAll { $0.artifactID == package.artifactID }
                    complete(true)
                } catch {
                    complete(false)
                    presentNotice(title: "Unable to Remove Package", message: error.readableMessage)
                }
                isPreparingPackage = false
                updateRows()
                refreshPackages()
            }
        }
        remove.image = UIImage(systemName: "trash")
        let configuration = UISwipeActionsConfiguration(actions: [remove])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    private func openIcon() {
        guard let repositoryLookup, let packageID = iconPackageID, let png = iconData,
              let filename = try? DistributionIconFile.filename(packageID: packageID) else { return }
        let page = DistributionIconController(projectName: projectName, packageID: packageID, png: png, filename: filename, repositoryLookup: repositoryLookup)
        navigationController?.pushViewController(page, animated: true)
    }

    private func share(_ artifactID: String, from anchor: UIView) {
        guard let package = packages.first(where: { $0.artifactID == artifactID }),
              !isPreparingPackage, presentedViewController == nil else { return }
        isPreparingPackage = true
        Task { [weak self] in
            guard let self else { return }
            await DistributionPublishing.share(package.item, from: self, anchor: anchor) { [weak self] in self?.updateRows() }
            isPreparingPackage = false
        }
    }

    private func chosenPackages() -> [DistributionPackage] {
        BuildBootstrap.allCases.flatMap { target in
            packages.filter { $0.bootstrap == target && selectedPackages.contains($0.artifactID) }
        }
    }

    /// The selected packages, roothide's first, in one publish.
    @objc private dynamic func publish() {
        let chosen = chosenPackages()
        guard !chosen.isEmpty, !isPreparingPackage,
              Set(chosen.map(\.architecture)).count == chosen.count else { return }
        isPreparingPackage = true
        updateRows()
        Task { [weak self] in
            guard let self else { return }
            await DistributionPublishing.publish(chosen.map(\.item), from: self)
            isPreparingPackage = false
            updateRows()
        }
    }

    /// The selected packages, roothide's first, as one GitHub Release.
    @objc private dynamic func publishRelease() {
        let chosen = chosenPackages()
        guard !chosen.isEmpty, !isPreparingPackage else { return }
        isPreparingPackage = true
        updateRows()
        Task { [weak self] in
            guard let self else { return }
            await DistributionPublishing.release(chosen.map(\.item), projectName: projectName, from: self)
            isPreparingPackage = false
            updateRows()
        }
    }

    // MARK: - Removal

    private func setRemovalMode(_ enabled: Bool) {
        guard !isPreparingPackage, !enabled || !packages.isEmpty else { return }
        isRemovingPackages = enabled
        removalSelection.removeAll()
        updateRows()
    }

    private func updateRemovalControls() {
        navigationItem.hidesBackButton = isRemovingPackages
        moreButton.isEnabled = !isPreparingPackage
        if isRemovingPackages {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: String(localized: "Cancel"),
                primaryAction: UIAction { [weak self] _ in self?.setRemovalMode(false) },
            )
            let allSelected = !packages.isEmpty && removalSelection.count == packages.count
            navigationItem.rightBarButtonItems = [UIBarButtonItem(
                title: allSelected ? String(localized: "Deselect All") : String(localized: "Select All"),
                primaryAction: UIAction { [weak self] _ in
                    guard let self, !isPreparingPackage else { return }
                    removalSelection = allSelected ? [] : Set(packages.map(\.artifactID))
                    updateRows()
                },
            )]
            navigationItem.leftBarButtonItem?.isEnabled = !isPreparingPackage
            navigationItem.rightBarButtonItem?.isEnabled = !isPreparingPackage && !packages.isEmpty
            removalButton.title = String(localized: "Remove (\(removalSelection.count))")
            removalButton.isEnabled = !isPreparingPackage && !removalSelection.isEmpty
            toolbarItems = [.flexibleSpace(), removalButton, .flexibleSpace()]
        } else {
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItems = [buildButton, moreButton]
            toolbarItems = nil
        }
        navigationController?.setToolbarHidden(!isRemovingPackages, animated: false)
    }

    private func confirmRemoval() {
        let chosen = packages.filter { removalSelection.contains($0.artifactID) }
        guard isRemovingPackages, !isPreparingPackage, !chosen.isEmpty else { return }
        presentConfirmation(
            title: "Remove \(chosen.count) Local Packages?",
            message: "These files will no longer be available to share or publish. You will need to build them again. Installed packages, repository copies, logs and debug symbols are kept.",
            confirmTitle: "Remove",
            destructive: true,
        ) { [weak self] in
            self?.removePackages(chosen)
        }
    }

    private func removePackages(_ chosen: [DistributionPackage]) {
        guard isRemovingPackages, !isPreparingPackage else { return }
        isPreparingPackage = true
        packageReader?.cancel()
        updateRows()
        Task { [weak self] in
            guard let self else { return }
            var removed: Set<String> = []
            var failures: [String] = []
            for package in chosen {
                do {
                    try await DistributionPackages.remove(package)
                    removed.insert(package.artifactID)
                } catch {
                    failures.append("\(package.bootstrap.rawValue), \(package.version): \(error.readableMessage)")
                }
            }
            packages.removeAll { removed.contains($0.artifactID) }
            selectedPackages.subtract(removed)
            removalSelection.subtract(removed)
            isPreparingPackage = false
            if failures.isEmpty { setRemovalMode(false) }
            updateRows()
            if !failures.isEmpty {
                let summary = String(localized: "Removed \(removed.count) packages; \(failures.count) could not be removed.")
                presentNotice(title: "Unable to Remove Package", message: ([summary] + failures).joined(separator: "\n\n"))
            }
        }
    }

    // MARK: - Actions

    @objc private dynamic func build() {
        let targets = BuildBootstrap.allCases.filter { selectedTargets.contains($0) }
        guard case let .ready(blockers, issues) = checkState, blockers.isEmpty, !targets.isEmpty,
              let method, method.canBuild, !isPreparingPackage else { return }
        let open = { [weak self] in
            guard let self else { return }
            navigationController?.pushViewController(
                DistributionBuildController(projectName: projectName, targets: targets, method: method),
                animated: true,
            )
        }
        let asked = targets.flatMap { issuesByTarget[$0] ?? [] }
        let confirming = asked.isEmpty ? issues : asked
        guard !confirming.isEmpty else {
            open()
            return
        }
        presentConfirmation(title: "Build Anyway?", message: "Some details still need attention before other people install this package.", confirmTitle: "Build", onConfirm: open)
    }

    @objc private dynamic func prepare() {
        guard !checkState.isChecking, let onPrepare else { return }
        let prompt = if method == .script {
            String(localized: "Prepare this workspace for distribution: run apelin_project_check_distribution and fix everything it lists, and make sure its build script writes a release package for each target when APELIN_CONFIGURATION is release, with the package’s real name, identifier, author and a new version. Then tell me what you changed. Do not build yet.")
        } else if selectedTargets.count == 1, let target = selectedTargets.first {
            String(localized: "Prepare this project for distribution to \(target.rawValue): run apelin_project_check_distribution, fix everything it lists (the package’s name, description, author and version, its identifiers, and the app’s icon if it has one), then tell me what you changed. Do not build yet.")
        } else {
            String(localized: "Prepare this project for distribution: run apelin_project_check_distribution, fix everything it lists (the package’s name, description, author and version, its identifiers, and the app’s icon if it has one), then tell me what you changed. Do not build yet.")
        }
        dismiss(animated: true) { onPrepare(prompt) }
    }
}

/// Preview and import are local; only confirming the named destination writes to GitHub.
@MainActor
private final class DistributionIconController: TableController, UIDocumentPickerDelegate {
    private let projectName: String
    private let packageID: String?
    private var repository: String?
    private var repositoryDetail = String(localized: "Loading…")
    private var png: Data?
    private var detail: String?
    private var busy = false { didSet { tableView.reloadData() } }

    private let repositoryLookup: Task<DistributionRepository?, Error>

    init(projectName: String, packageID: String, png: Data, filename: String, repositoryLookup: Task<DistributionRepository?, Error>) {
        self.repositoryLookup = repositoryLookup
        self.projectName = projectName
        self.packageID = packageID
        self.png = png
        detail = "Distribution/" + filename
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Package Icon")
        Task { [weak self] in
            guard let self else { return }
            do {
                repository = try await repositoryLookup.value?.fullName
                repositoryDetail = repository ?? String(localized: "Link a package repository in Settings → Git.")
            } catch { repositoryDetail = error.readableMessage }
            tableView.reloadData()
        }
    }

    override func numberOfSections(in _: UITableView) -> Int { 2 }
    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 2 : 3 }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none
        var value = cell.defaultContentConfiguration()
        var actionable = false
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            value.text = png == nil ? String(localized: "No Project Icon") : "256 × 256 PNG"
            value.secondaryText = detail
            value.image = png.flatMap { UIImage(data: $0) } ?? UIImage(systemName: "photo")
            value.imageProperties.maximumSize = CGSize(width: 96, height: 96)
        case (0, 1):
            value.text = String(localized: "Choose Image…")
            actionable = true
        case (1, 0):
            value.text = String(localized: "Package Repository")
            value.secondaryText = repositoryDetail
        case (1, 1):
            value.text = String(localized: "Destination File")
            value.secondaryText = packageID.map { DistributionIconStatus.path(for: $0) } ?? String(localized: "A unique package ID is required.")
        default:
            value.text = busy ? String(localized: "Working…") : String(localized: "Push Package Icon…")
            actionable = repository != nil && packageID != nil && png != nil
            if !actionable { value.textProperties.color = .tertiaryLabel }
        }
        if actionable {
            value.textProperties.color = busy ? .tertiaryLabel : .tintColor
            cell.selectionStyle = busy ? .none : .default
            cell.accessibilityTraits = busy ? [.button, .notEnabled] : .button
        }
        value.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = value
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !busy else { return }
        if indexPath.section == 0, indexPath.row == 1 {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        } else if indexPath.section == 1, indexPath.row == 2, let png, let packageID, let repository {
            checkDestination(png, packageID: packageID, repository: repository)
        }
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            png = try DistributionIconFile.importImage(from: url, projectName: projectName, packageID: packageID)
            detail = "Distribution/" + (try DistributionIconFile.filename(packageID: packageID))
            tableView.reloadData()
        } catch { presentNotice(title: "Package Icon", message: error.readableMessage) }
    }

    private func checkDestination(_ data: Data, packageID: String, repository: String) {
        busy = true
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false }
            do {
                let snapshot = try await ApelinService.app.distributionIconStatus(packageID: packageID, png: data)
                guard viewIfLoaded?.window != nil else { return }
                guard snapshot.repository == repository else {
                    presentNotice(title: "Package Icon", message: "The linked repository changed. Reopen this page.")
                    return
                }
                if snapshot.identical {
                    presentNotice(title: "Package Icon", message: "The repository already contains this icon.")
                    return
                }
                presentConfirmation(
                    title: snapshot.blobSHA == nil ? "Add Package Icon?" : "Replace Package Icon?",
                    message: String.LocalizationValue("\(snapshot.repository), \(snapshot.branch)\n\(snapshot.path)"),
                    confirmTitle: "Push", destructive: snapshot.blobSHA != nil,
                ) { [weak self] in self?.upload(data, snapshot: snapshot) }
            } catch { presentNotice(title: "Package Icon", message: error.readableMessage) }
        }
    }

    private func upload(_ data: Data, snapshot: DistributionIconStatus) {
        busy = true
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false }
            do {
                _ = try await ApelinService.app.distributionIconPublish(snapshot: snapshot, png: data)
                presentNotice(title: "Package Icon", message: "The icon is in the package repository.")
            } catch { presentNotice(title: "Package Icon", message: error.readableMessage) }
        }
    }
}

/// The project folder's identity, read from its own manifest after the
/// folder is resolved inside `Projects/`.
enum DistributionProject {
    struct Manifest {
        var id: String
        var method: ProjectBuildMethod
        var package: (id: String, version: String)?
    }

    static func id(named name: String) async throws -> String {
        let project = try await resolve(named: name)
        if let blocker = project.method.blocker {
            throw ApelinError(.badRequest, blocker)
        }
        return project.id
    }

    static func resolve(named name: String) async throws -> Manifest {
        try await Task.detached { () throws -> Manifest in
            guard let root = DataFolder.app.project(named: name),
                  let canonical = CanonicalPath.resolve(root.path),
                  let projects = CanonicalPath.resolve(DataFolder.app.projects.path), canonical == projects + "/" + name,
                  let manifest = CanonicalPath.resolve(root.appendingPathComponent("apelin-project.json").path), manifest == canonical + "/apelin-project.json"
            else { throw ApelinError(.notFound, String(localized: "This project is no longer available.")) }
            let value = try JSONCoding.decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: manifest)))
            guard let id = value["projectID"]?.stringValue else { throw ApelinError(.notFound, String(localized: "This project is no longer available.")) }
            let method = ProjectBuildMethod(manifest: value)
            let package: (String, String)? = if method == .description, let pid = value["package"]?["id"]?.stringValue, let ver = value["package"]?["version"]?.stringValue {
                (pid, ver)
            } else {
                nil
            }
            return Manifest(id: id, method: method, package: package)
        }.value
    }
}

extension DistributionAdvice {
    static func issueRow(id: String, diagnostic: ProjectDiagnostic) -> FormRow {
        .value(
            id, title: title(of: diagnostic), detail: advice(for: diagnostic),
            style: .explanatory, systemImage: "exclamationmark.triangle.fill", tint: .systemOrange,
            detailColor: .secondaryLabel, textLines: 0, detailLines: 0,
        )
    }
}
