import ApelinProtocol
import UIKit

/// One provider's models, each opening the figures a conversation reads it
/// against: ported from Luros's Model Parameters page onto Apelin's per-model
/// limits store. Catalog values are shown until the reader sets their own.
final class ModelParametersController: FormTableController {
    private let account: AgentAccount
    private var models: [String]
    private var automaticLimits: [String: AgentModelLimits] = [:]
    private var liveEfforts: [String: [AgentReasoningEffort]] = [:]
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
            let response = try? await ApelinService.app.agentModelList(provider: provider, limitsFor: asked)
            guard !Task.isCancelled, let self else { return }
            if let limits = response?.limits {
                automaticLimits = limits
            }
            if let efforts = response?.reasoningEfforts {
                liveEfforts = efforts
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
            let automatic = automaticLimits[model]
            let detail = saved.map { Self.detail(for: $0) }
                ?? (automatic?.contextWindow.map { String(localized: "\($0.formatted()) tokens") })
            return .value(
                model, title: model, detail: detail, style: .value1,
                systemImage: "cpu", image: (ModelBrand.brand(for: model)?.icon ?? provider.icon).map { .rendered($0, id: model) },
                imageMaxSize: 29, reserveImageSize: true,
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

    private static func detail(for limits: AgentModelLimits) -> String {
        if let window = limits.contextWindow {
            return String(localized: "\(window.formatted()) tokens")
        }
        let hasTokenLimits = limits.maxOutputTokens != nil
        switch (hasTokenLimits, limits.reasoning, limits.images) {
        case (false, nil, nil): return String(localized: "Automatic")
        case (true, nil, nil): return String(localized: "Custom token limits")
        case (false, true, nil): return String(localized: "Thinking levels on")
        case (false, false, nil): return String(localized: "Thinking levels off")
        case (false, nil, true): return String(localized: "Image input on")
        case (false, nil, false): return String(localized: "Image input off")
        default: return String(localized: "Custom model settings")
        }
    }

    private func open(_ model: String) {
        let catalogSupportsReasoning = !ComposerModelSelection.catalogEfforts(for: model, in: account).isEmpty
            || !(liveEfforts[model] ?? []).isEmpty
        let page = ModelLimitsController(
            provider: account.provider,
            model: model,
            automatic: automaticLimits[model],
            catalogSupportsReasoning: catalogSupportsReasoning,
        )
        page.onSave = { [weak self] in self?.updateRows() }
        navigationController?.pushViewController(page, animated: true)
    }
}
