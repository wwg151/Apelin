import ApelinProtocol
import UIKit

/// One provider's models, each opening the figures a conversation reads it
/// against: ported from Luros's Model Parameters page onto Apelin's per-model
/// limits store. Catalog values are shown until the reader sets their own.
final class ModelParametersController: FormTableController {
    private let account: AgentAccount
    private var models: [String]
    private var automaticLimits: [String: AgentModelLimits] = [:]
    private var capabilities: [String: AgentModelCapabilities] = [:]
    private var parameters: [String: AgentModelParameters] = [:]
    private var loader: Task<Void, Never>?
    @objc private dynamic var loaded = false

    init(account: AgentAccount) {
        self.account = account
        let provider = account.provider
        let enabled = EnabledModels.ids(for: provider)
        models = Set(account.models ?? [])
            .union(enabled)
            .union(EnabledModels.customIDs(for: provider))
            .subtracting(EnabledModels.hiddenIDs(for: provider))
            .sorted()
        super.init()
    }

    deinit { loader?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Model Parameters")
        navigationItem.largeTitleDisplayMode = .never
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        updateRows()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard loader == nil else { return }
        let wanted = models
        guard !wanted.isEmpty else {
            loaded = true
            updateRows()
            return
        }
        loader = Task { [weak self, provider = account.provider] in
            let asked = Array(wanted.prefix(AgentModelListRequest.maximumLimitsAsked))
            let response = try? await ApelinService.app.agentModelList(provider: provider, limitsFor: asked, detailsOnly: true)
            guard !Task.isCancelled, let self else { return }
            if let limits = response?.limits {
                automaticLimits = limits
            }
            if let caps = response?.capabilities {
                capabilities = caps
            }
            parameters = response?.modelParameters ?? [:]
            if let efforts = response?.reasoningEfforts {
                LiveModelLevels.save(efforts, for: provider)
            }
            loaded = true
            updateRows()
        }
    }

    private func updateRows() {
        let provider = account.provider
        guard !models.isEmpty else {
            apply([FormSection("models", header: AccountNames.groupTitle(for: account), rows: [
                .value("empty", title: loaded ? String(localized: "No models") : String(localized: "Loading…"), style: .plain, textColor: .secondaryLabel, centered: true),
            ])])
            return
        }
        let rows: [FormRow] = models.map { model in
            let saved = ModelLimitsStore.limits(for: provider, model: model)
            let automatic = parameters[model]?.limits ?? automaticLimits[model]
            let window = saved?.contextWindow ?? automatic?.contextWindow ?? capabilities[model]?.contextWindow
            return .value(
                model, title: model, detail: window.map { String(localized: "\($0.formatted()) tokens") }, style: .value1,
                detailColor: .secondaryLabel, textLines: 0, detailLines: 1,
                accessory: .disclosureIndicator,
                onSelect: { [weak self] in self?.open(model) },
            )
        }
        apply([FormSection(
            "models",
            header: AccountNames.groupTitle(for: account),
            footer: String(localized: "A figure set here is the one your conversations read this model against, in place of what the catalog and the provider report."),
            rows: rows,
        )])
    }

    private func open(_ model: String) {
        let catalog = capabilities[model]
        let modelParameters = parameters[model]
        let catalogSupportsReasoning = modelParameters?.limits?.reasoning
            ?? catalog?.reasoning
            ?? !ComposerModelSelection.catalogEfforts(for: model, in: account).isEmpty
        let page = ModelLimitsController(
            account: account,
            model: model,
            automatic: modelParameters?.limits ?? automaticLimits[model],
            catalogSupportsReasoning: catalogSupportsReasoning,
            capabilities: catalog,
            parameters: modelParameters,
        )
        page.onSave = { [weak self] in self?.updateRows() }
        navigationController?.pushViewController(page, animated: true)
    }
}
