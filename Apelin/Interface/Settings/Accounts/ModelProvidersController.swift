import ApelinProtocol
import Then
import UIKit

/// Settings ▸ Model Providers: every provider Apelin can sign in to, in the
/// grouped layout Luros uses. Signed-in ones first, each with who it is
/// signed in as under its name and a `…` menu (Rename Account,
/// Edit, Add Account, Models, Model Parameters, Sign Out); then the
/// rest, those signed in to with an account apart from those that take a
/// typed key. A search field narrows the list by name.
final class ModelProvidersController: FormTableController, UISearchResultsUpdating {
    private var accounts: [AgentAccount] = []
    @objc private dynamic var loaded = false
    @objc private dynamic var failure: Error?
    @objc private dynamic var query = ""
    private var loader: Task<Void, Never>?
    deinit {
        loader?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Model Providers")
        navigationItem.backButtonDisplayMode = .minimal
        installSearch(placeholder: String(localized: "Search"), updater: self).searchBar.autocapitalizationType = .none
        if let cached = AccountCatalogCache.shared.cachedAccounts {
            accounts = cached
            loaded = true
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(namesChanged),
            name: .apelinAccountNamesChanged,
            object: nil,
        )
        NotificationCenter.default.addObserver(self, selector: #selector(regroup), name: ModelCatalogUpdater.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadAccounts), name: ModelCatalogUpdater.didInstall, object: nil)
        regroup()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadAccounts()
    }

    @objc private dynamic func reloadAccounts() {
        loader?.cancel()
        formDataSource.beginLoad()
        loader = Task { [weak self] in
            do {
                let list = try await AccountCatalogCache.shared.accounts(forceRefresh: true)
                guard !Task.isCancelled, let self else { return }
                accounts = list
                failure = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                failure = error
            }
            guard let self else { return }
            loaded = true
            regroup()
        }
    }

    @objc private dynamic func namesChanged() {
        regroup()
    }

    @objc dynamic func updateSearchResults(for searchController: UISearchController) {
        let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        guard text != query else { return }
        query = text
        regroup()
    }

    @objc private dynamic func regroup() {
        var sections = providerSections()
        if query.isEmpty { sections.append(catalogSection()) }
        apply(sections)
    }

    private func catalogSection() -> FormSection {
        let updater = ModelCatalogUpdater.shared
        let detail: String
        if let catalog = updater.summary {
            let date = catalog.generatedAt.formatted(date: .abbreviated, time: .shortened)
            let count = String(localized: "Models: \(catalog.count.formatted())")
            detail = "\(date)\n\(count)"
        } else {
            detail = updater.busy ? String(localized: "Loading…") : String(localized: "Unavailable")
        }
        let feedback: String? = switch updater.feedback {
        case .updated: String(localized: "Model catalog updated.")
        case .current: String(localized: "The model catalog is up to date.")
        case .failed: String(localized: "Couldn’t update the model catalog. Try again later.")
        case nil: nil
        }
        let action = updater.busy ? String(localized: "Checking…") : String(localized: "Update Now")
        return FormSection(
            "modelCatalog", header: String(localized: "Model Catalog"),
            footer: String(localized: "Automatic updates check GitHub when you open or return to Apelin. After a successful check, Apelin waits 24 hours."),
            rows: [
                .value(
                    "catalog.date", title: String(localized: "Catalog Date"), detail: detail,
                    style: .stacked, detailColor: .secondaryLabel, detailLines: 0,
                ),
                .value(
                    "catalog.update", title: action, detail: feedback, style: .subtitle,
                    textColor: updater.busy ? .secondaryLabel : .tintColor, detailColor: .secondaryLabel,
                    textLines: 0, detailLines: 0, spinner: updater.busy, enabled: !updater.busy,
                    a11y: FormAccessibility(label: action, value: feedback, traits: updater.busy ? [.button, .notEnabled] : .button),
                    onSelect: { updater.update(manual: true) },
                ),
                .toggle("catalog.automatic", title: String(localized: "Automatic Updates"), isOn: updater.automatic) { updater.automatic = $0 },
            ],
        )
    }

    private func providerSections() -> [FormSection] {
        if !loaded { return [FormSection("status", rows: [.waiting()])] }
        if let failure, accounts.isEmpty {
            return [FormSection("status", rows: [.value("unavailable", title: String(localized: "Model Providers Unavailable"), detail: ProviderLoginController.unavailableText(failure), style: .stacked, detailColor: .secondaryLabel)])]
        }
        let shown = query.isEmpty ? accounts : accounts.filter {
            $0.provider.displayName.localizedStandardContains(query)
                || ($0.account ?? "").localizedStandardContains(query)
                || (AccountNames.customName(for: $0.provider) ?? "").localizedStandardContains(query)
        }
        let groups: [(id: String, title: String, items: [AgentAccount])] = [
            ("signedIn", String(localized: "Signed In"), shown.filter(\.signedIn)),
            ("accounts", String(localized: "Sign In with an Account"), shown.filter { !$0.signedIn && $0.method != .apiKey }),
            ("keys", String(localized: "API Keys"), shown.filter { !$0.signedIn && $0.method == .apiKey }),
        ].filter { !$0.items.isEmpty }
        guard !groups.isEmpty else {
            return [FormSection("status", rows: [.value("empty", title: String(localized: "No Results"), style: .plain, textColor: .secondaryLabel, centered: true)])]
        }
        let footer = LinkedPackage.kwwkVersion.map { String(localized: "Credentials stay in this device’s keychain. Currently using kwwk \($0).") }
            ?? String(localized: "Credentials stay in this device’s keychain.")
        return groups.enumerated().map { index, group in
            FormSection(group.id, header: group.title, footer: index == groups.count - 1 ? footer : nil, rows: group.items.map { account in
                .value(
                    account.provider.rawValue,
                    title: account.signedIn ? AccountNames.title(for: account) : account.provider.displayName,
                    detail: account.signedIn ? Self.signedInLine(account) : nil,
                    style: account.signedIn ? .stacked : .plain,
                    systemImage: "cpu", image: account.provider.icon.map { .rendered($0, id: account.provider.rawValue) }, imageMaxSize: 29, reserveImageSize: true,
                    detailColor: .secondaryLabel, textLines: 1, detailLines: account.signedIn ? 2 : 1,
                    accessory: account.signedIn ? .none : .disclosureIndicator,
                    accessoryView: account.signedIn ? { [weak self] in
                        UIButton(type: .system).then {
                            $0.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
                            $0.showsMenuAsPrimaryAction = true
                            $0.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.accountActions(account) ?? []) }])
                            $0.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
                            $0.accessibilityLabel = String(localized: "\(AccountNames.title(for: account)) Options")
                        }
                    } : nil,
                    menu: account.signedIn ? { [weak self] in UIMenu(children: self?.accountActions(account) ?? []) } : nil,
                    onSelect: account.signedIn ? nil : { [weak self] in self?.signIn(account) },
                )
            })
        }
    }

    /// Who is signed in and until when, as Luros writes it under the name:
    /// the provider beside the account label when the reader gave the account
    /// a name of their own, so the page still says what it belongs to.
    private static func signedInLine(_ account: AgentAccount) -> String {
        let label = account.account?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLabel = label?.isEmpty == false
        var line: String
        if AccountNames.customName(for: account.provider) != nil {
            if let label, hasLabel {
                line = "\(account.provider.displayName), \(label)"
            } else {
                line = account.provider.displayName
            }
        } else if let label, hasLabel {
            line = label
        } else {
            line = String(localized: "Signed In")
        }
        if let expiresAt = account.expiresAt {
            let date = expiresAt.formatted(date: .abbreviated, time: .shortened)
            line = expiresAt < Date()
                ? String(localized: "\(line), expired \(date)")
                : String(localized: "\(line), until \(date)")
        }
        return line
    }

    private func accountActions(_ account: AgentAccount) -> [UIMenuElement] {
        [
            UIAction(title: String(localized: "Rename Account"), image: UIImage(systemName: "tag")) { [weak self] _ in
                self?.renameAccount(account)
            },
            UIAction(title: String(localized: "Edit"), image: UIImage(systemName: account.isAPIKeyAccount ? "pencil" : "arrow.clockwise")) { [weak self] _ in self?.signIn(account) },
            UIAction(title: String(localized: "Add Account"), image: UIImage(systemName: "person.badge.plus")) { [weak self] _ in
                self?.addAccount(account)
            },
            UIAction(title: String(localized: "Models"), image: UIImage(systemName: "checklist")) { [weak self] _ in self?.presentPageAsFormSheet(ModelActivationController(account: account)) },
            UIAction(title: String(localized: "Model Parameters"), image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentPageAsFormSheet(ModelParametersController(account: account))
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Sign Out"), image: UIImage(systemName: "rectangle.portrait.and.arrow.right"), attributes: .destructive) { [weak self] _ in self?.confirmSignOut(account) },
            ]),
        ]
    }

    private func renameAccount(_ account: AgentAccount) {
        let provider = account.provider
        presentTextInput(
            title: "Rename Account",
            message: "Enter a custom name for this account, or leave it empty to use the default name.",
            placeholder: "Account Name",
            text: AccountNames.customName(for: provider) ?? "",
            doneTitle: "Rename",
        ) { [weak self] name in
            AccountNames.save(name, for: provider)
            self?.regroup()
        }
    }

    private func addAccount(_ account: AgentAccount) {
        let kind = account.provider.kind
        // Prefer a numbered account over a legacy compatible endpoint.
        let free = accounts.filter { !$0.signedIn && $0.provider.kind == kind }
        guard let next = free.first(where: { $0.provider.primary == kind }) ?? free.first else {
            presentNotice(title: "Add Account", message: "No account slots are available for this provider. Sign out of an account first.")
            return
        }
        signIn(next)
    }

    private func signIn(_ account: AgentAccount) {
        guard account.signedIn else {
            // A cached free slot may have been filled in another window.
            Task { [weak self] in
                do {
                    let list = try await AccountCatalogCache.shared.accounts(forceRefresh: true)
                    guard let self, view.window != nil, presentedViewController == nil || presentedViewController is UISearchController else { return }
                    accounts = list
                    regroup()
                    guard let free = list.first(where: { !$0.signedIn && $0.provider == account.provider }) else { return }
                    presentLogin(free)
                } catch { self?.presentNotice(title: "Provider Unavailable", message: error.readableMessage) }
            }
            return
        }
        presentLogin(account)
    }

    private func presentLogin(_ account: AgentAccount) {
        let page = ProviderLoginController(account: account)
        page.onFinish = { [weak self] in self?.reloadAccounts() }
        page.isModalInPresentation = true
        presentPageAsFormSheet(page)
    }

    private func confirmSignOut(_ account: AgentAccount) {
        let provider = account.provider
        let name = AccountNames.groupTitle(for: account)
        presentConfirmation(
            title: "Sign Out of \(name)?", message: "Agent sessions that use it stop working until you sign in again.",
            confirmTitle: "Sign Out", destructive: true,
        ) { [weak self] in
            Task { [weak self] in
                do {
                    try await ApelinService.app.agentSignOut(provider: provider)
                    AccountCatalogCache.shared.invalidate()
                    if ComposerModelSelection.current?.provider == provider { ComposerModelSelection.current = nil }
                    EnabledModels.remove(for: provider)
                    AccountNames.remove(for: provider)
                    self?.reloadAccounts()
                } catch { self?.presentNotice(title: "Unable to Sign Out", message: error.readableMessage) }
            }
        }
    }
}
