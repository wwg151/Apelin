import ApelinProtocol
import UIKit

final class ModelLimitsController: FormTableController {
    @objc dynamic var onSave: (() -> Void)?
    private let provider: AgentProvider
    private let model: String
    private let automatic: AgentModelLimits?
    private let modelCapabilities: AgentModelCapabilities?
    private let parameters: AgentModelParameters?
    private let catalogSupportsReasoning: Bool
    private let efforts: [AgentReasoningEffort]
    private let tiers: [AgentServiceTier]
    private var options: ModelLimitsStore.Options
    private var reasoningEnabled: Bool
    private var images: Bool?
    private var wireAPI: String?
    private let windowField = UITextField()
    private let outputField = UITextField()
    private let glyph = "slider.horizontal.3"

    init(account: AgentAccount, model: String, automatic: AgentModelLimits?, catalogSupportsReasoning: Bool, capabilities: AgentModelCapabilities? = nil, parameters: AgentModelParameters? = nil) {
        provider = account.provider
        self.model = model
        self.automatic = automatic
        modelCapabilities = capabilities
        self.parameters = parameters
        let supportsReasoning = parameters?.limits?.reasoning ?? capabilities?.reasoning ?? catalogSupportsReasoning
        self.catalogSupportsReasoning = supportsReasoning
        if let listed = parameters?.reasoningEfforts ?? capabilities?.reasoningEfforts {
            efforts = ComposerModelSelection.catalogEfforts(listed: listed)
        } else {
            efforts = ComposerModelSelection.catalogEfforts(for: model, in: account)
        }
        tiers = parameters?.serviceTiers ?? account.serviceTiers?[model] ?? []
        options = ModelLimitsStore.options(for: account.provider, model: model)
        let saved = ModelLimitsStore.limits(for: account.provider, model: model)
        reasoningEnabled = saved?.reasoning ?? supportsReasoning
        images = saved?.images
        wireAPI = saved?.wireAPI
        super.init()
        windowField.text = saved?.contextWindow.map(String.init)
        outputField.text = saved?.maxOutputTokens.map(String.init)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = model
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = .text(String(localized: "Save")) { [weak self] in self?.saveLimits() }
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        for field in [windowField, outputField] {
            field.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
            field.adjustsFontForContentSizeCategory = true
            field.keyboardType = .numberPad
            field.textAlignment = .right
            field.frame = CGRect(x: 0, y: 0, width: 120, height: 30)
            field.addAction(UIAction { [weak self] _ in self?.refreshFigures() }, for: .editingChanged)
        }
        refreshFigures()
    }

    private var followsCatalog: Bool {
        [windowField, outputField].allSatisfy { ($0.text ?? "").isEmpty }
    }

    private var catalogLine: String {
        guard let catalog = modelCapabilities else { return String(localized: "Not in Any Catalog") }
        let name = catalog.catalogName ?? model
        let copy: String = switch catalog.source {
        case "live":
            String(localized: "Live Provider")
        case "models.dev":
            "models.dev"
        case "family":
            String(localized: "Inherited from \(name)")
        default:
            String(localized: "Built-in Catalog")
        }
        var line = copy
        if catalog.source != "family" {
            let address = catalog.catalogProvider.flatMap { $0.isEmpty ? nil : "\($0)/\(name)" } ?? name
            line = String(localized: "\(line), \(address)")
        }
        var figures: [String] = []
        if let window = catalog.contextWindow {
            figures.append(String(localized: "\(window.formatted()) tokens"))
        }
        if let tokens = catalog.maxTokens {
            figures.append(String(localized: "\(tokens.formatted()) tokens"))
        }
        if let wire = catalog.wireAPI, !wire.isEmpty {
            figures.append(wire)
        }
        if !figures.isEmpty {
            let joined = figures.joined(separator: " / ")
            line = String(localized: "\(line), \(joined)")
        }
        return line
    }

    /// The catalog figures the fields fill with: what a session resolves the
    /// model to, and the entry's own where the provider gave none.
    private var catalogWindow: Int? {
        automatic?.contextWindow ?? modelCapabilities?.contextWindow
    }

    private var catalogOutput: Int? {
        automatic?.maxOutputTokens ?? modelCapabilities?.maxTokens
    }

    private var catalogImages: Bool {
        automatic?.images ?? modelCapabilities?.acceptsImages ?? true
    }

    private func refreshFigures() {
        let typed: Int? = if case let .success(window) = Self.number(in: windowField) {
            window.flatMap { AgentModelLimits.contextWindowRange.contains($0) ? $0 : nil }
        } else { nil }
        windowField.placeholder = String(localized: "Model's Own")
        let output = AgentModelLimits.automaticOutput(catalogOutput, window: typed)
        if let output, typed != nil {
            outputField.placeholder = String(localized: "Automatic (\(output.formatted()))")
        } else {
            outputField.placeholder = String(localized: "Model's Own")
        }
        updateSections()
    }

    private func figureRow(_ id: String, title: String, field: UITextField) -> FormRow {
        field.accessibilityLabel = title
        return .value(id, title: title, style: .plain, systemImage: glyph, textLines: 0, accessoryView: { field }, onSelect: { field.becomeFirstResponder() })
    }

    private func updateSections() {
        var catalog: [FormRow] = [
            .value("entry", title: String(localized: "Catalog Entry"), detail: catalogLine, systemImage: "book",
                   detailColor: modelCapabilities == nil ? .secondaryLabel : .label, textLines: 0, detailLines: 0),
        ]
        let hasFigures = catalogWindow != nil || catalogOutput != nil
        catalog.append(.value("follow", title: String(localized: "Apply Catalog Figures"), systemImage: glyph, textLines: 0,
                              toggle: followsCatalog, onToggle: { [weak self] on in
            guard let self else { return }
            if on {
                windowField.text = nil
                outputField.text = nil
            } else {
                windowField.text = catalogWindow.map(String.init)
                outputField.text = catalogOutput.map(String.init)
                windowField.becomeFirstResponder()
                windowField.selectAll(nil)
            }
            refreshFigures()
        }, enabled: hasFigures || !followsCatalog))
        var capabilities: [FormRow] = []
        let catalogImages = self.catalogImages
        if ![.trae, .traeIntl].contains(provider.kind) {
            capabilities.append(.toggle("images", title: String(localized: "Takes Images"), systemImage: glyph, isOn: images ?? catalogImages) { [weak self] on in
                guard let self else { return }
                images = on == catalogImages ? nil : on
                updateSections()
            })
        }
        capabilities.append(.toggle("reasoning", title: String(localized: "Reasons Before Answering"), systemImage: glyph, isOn: reasoningEnabled) { [weak self] on in
            self?.reasoningEnabled = on
            self?.updateSections()
        })
        var routing = [choiceRow(tiers: false)]
        if supportsWireProtocolOverride {
            routing.append(.value("wire", title: String(localized: "Wire Protocol"), detail: wireProtocolSummary, systemImage: glyph,
                                  detailColor: .secondaryLabel, textLines: 0, detailLines: 0, accessory: .disclosureIndicator,
                                  onSelect: { [weak self] in self?.chooseWireProtocol() }))
        }
        if provider.kind == .openAICodex { routing.append(choiceRow(tiers: true)) }
        apply([
            FormSection("catalog", footer: String(localized: "Use the catalog values or enter your own token limits."), rows: catalog),
            FormSection("window", footer: String(localized: "Tokens a conversation may take before your agent compacts it. Leave it empty to use the catalog's figure, or the model's own."), rows: [
                figureRow("window", title: String(localized: "Context Window"), field: windowField),
            ]),
            FormSection("output", footer: String(localized: "The most a reply may be. Leave it empty to use the catalog's figure, or the model's own."), rows: [
                figureRow("output", title: String(localized: "Max Output Tokens"), field: outputField),
            ]),
            FormSection("model", footer: String(localized: "A switch here overrides the catalog. A model read as text only is sent no images: theirs are dropped before the message goes."), rows: capabilities),
            FormSection("routing", footer: String(localized: "Leave these options on Automatic unless a newly released model is missing thinking levels, service tiers, or uses a different wire protocol."), rows: routing),
        ], animatingDifferences: false)
    }

    /// GitHub Copilot's models each take one of several wires, and an
    /// OpenAI-compatible endpoint may speak a different one from its account
    /// default; both let the reader pick it for a model here.
    private var supportsWireProtocolOverride: Bool {
        provider.kind == .githubCopilot || provider.kind == .openAICompatible
    }

    private var wireProtocolSummary: String {
        if let wireAPI, let wire = AgentModelWireProtocol(rawValue: wireAPI) {
            return wire.title
        }
        if let detected = parameters?.wireAPI ?? modelCapabilities?.wireAPI, !detected.isEmpty {
            return String(localized: "Automatic (\(detected))")
        }
        return String(localized: "Automatic")
    }

    private func chooseWireProtocol() {
        let picker = WireProtocolController()
        picker.title = String(localized: "Wire Protocol")
        picker.selected = wireAPI.flatMap(AgentModelWireProtocol.init(rawValue:))?.rawValue
        picker.changed = { [weak self] picked in
            self?.wireAPI = picked
            self?.updateSections()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func choiceRow(tiers isTier: Bool) -> FormRow {
        let title = isTier ? String(localized: "Service Tiers") : String(localized: "Reasoning Efforts")
        let selected = isTier ? options.tiers.map(\.rawValue) : options.efforts.map(\.rawValue)
        let available = isTier ? tiers.map(\.rawValue) : efforts.map(\.rawValue)
        let names = (selected.isEmpty ? available : selected).map {
            ParameterOptionsController.optionTitle($0, isTier: isTier)
        }.joined(separator: ", ")
        let detail = selected.isEmpty && !names.isEmpty ? String(localized: "Automatic (\(names))") : names
        return .value(isTier ? "tiers" : "efforts", title: title, detail: detail.isEmpty ? String(localized: "Automatic") : detail,
                      systemImage: glyph, detailColor: .secondaryLabel, textLines: 0, detailLines: 0, accessory: .disclosureIndicator, onSelect: { [weak self] in
            guard let self else { return }
            let picker = ParameterOptionsController()
            picker.title = title
            picker.isTier = isTier
            picker.selected = Set(selected)
            picker.changed = { [weak self] picks in
                guard let self else { return }
                if isTier {
                    options.tiers = AgentServiceTier.allCases.filter { picks.contains($0.rawValue) }
                } else {
                    options.efforts = AgentReasoningEffort.allCases.filter { picks.contains($0.rawValue) }
                    if !picks.isEmpty { reasoningEnabled = true }
                }
                updateSections()
            }
            navigationController?.pushViewController(picker, animated: true)
        })
    }

    private static func number(in field: UITextField) -> Result<Int?, Error> {
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.'\u{2019}\u{066C}"))
        let scalars = (field.text ?? "").unicodeScalars.filter { !separators.contains($0) }
        guard !scalars.isEmpty else { return .success(nil) }
        var value = 0
        for scalar in scalars {
            guard scalar.properties.numericType == .decimal, let digit = scalar.properties.numericValue,
                  value <= (Int.max - Int(digit)) / 10
            else { return .failure(CocoaError(.formatting)) }
            value = value * 10 + Int(digit)
        }
        return .success(value)
    }

    @objc private dynamic func saveLimits() {
        view.endEditing(true)
        guard case let .success(window) = Self.number(in: windowField), case let .success(output) = Self.number(in: outputField) else {
            presentNotice(title: "Invalid Token Limit", message: "Enter a whole number of tokens, or leave the field empty to use the automatic value.")
            return
        }
        let reasoning: Bool? = reasoningEnabled == catalogSupportsReasoning ? nil : reasoningEnabled
        let limits = AgentModelLimits(contextWindow: window, maxOutputTokens: output, reasoning: reasoning, images: images,
                                      wireAPI: wireAPI.flatMap(AgentModelWireProtocol.init(rawValue:))?.rawValue)
        let automaticWindow = automatic?.contextWindow
        if let problem = limits.problems(automaticWindow: automaticWindow).first {
            presentNotice(title: "Invalid Token Limit", message: Self.message(problem))
            return
        }
        confirm(limits.warnings(automaticWindow: automaticWindow)[...]) { [weak self] in
            guard let self else { return }
            ModelLimitsStore.save(limits, for: provider, model: model, options: options)
            onSave?()
            navigationController?.popViewController(animated: true)
        }
    }

    private func confirm(_ warnings: ArraySlice<AgentModelLimits.Warning>, then save: @escaping () -> Void) {
        guard let warning = warnings.first else { save(); return }
        presentConfirmation(title: "Save Token Limits?", message: Self.message(warning), confirmTitle: "Save") { [weak self] in
            self?.confirm(warnings.dropFirst(), then: save)
        }
    }

    private static func message(_ problem: AgentModelLimits.Problem) -> String.LocalizationValue {
        switch problem {
        case .contextWindowOutOfRange:
            "Enter a context window between \(AgentModelLimits.contextWindowRange.lowerBound.formatted()) and \(AgentModelLimits.contextWindowRange.upperBound.formatted()) tokens."
        case .maxOutputOutOfRange:
            "Enter a maximum output between \(AgentModelLimits.maxOutputRange.lowerBound.formatted()) and \(AgentModelLimits.maxOutputRange.upperBound.formatted()) tokens."
        case .outputNotBelowWindow:
            "Enter a maximum output smaller than the context window."
        }
    }

    private static func message(_ warning: AgentModelLimits.Warning) -> String.LocalizationValue {
        switch warning {
        case .smallContextWindow:
            "Apelin sends its instructions and tools with every request, so a context window under \(AgentModelLimits.smallContextWindow.formatted()) tokens leaves little room for the chat."
        case .outputTakesMostOfWindow:
            "A maximum output above half the context window leaves little room for the chat, and Apelin will compact the chat sooner."
        case .smallMaxOutput:
            "A maximum output under \(AgentModelLimits.smallMaxOutput.formatted()) tokens may cut off longer replies and the model’s thinking."
        }
    }
}

private final class WireProtocolController: FormTableController {
    var selected: String?
    var changed: ((String?) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        refresh()
    }

    private func refresh() {
        var rows: [FormRow] = [
            .checkmark("automatic", title: String(localized: "Automatic"), selected: selected == nil) { [weak self] in
                self?.selected = nil
                self?.changed?(nil)
                self?.refresh()
            },
        ]
        for wire in AgentModelWireProtocol.allCases {
            rows.append(.checkmark(wire.rawValue, title: wire.title, selected: selected == wire.rawValue) { [weak self] in
                self?.selected = wire.rawValue
                self?.changed?(wire.rawValue)
                self?.refresh()
            })
        }
        apply([FormSection("protocols", rows: rows)])
    }
}

private final class ParameterOptionsController: FormTableController {
    var selected = Set<String>()
    var isTier = false
    var changed: ((Set<String>) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        refresh()
    }

    static func optionTitle(_ value: String, isTier: Bool) -> String {
        if isTier {
            guard let tier = AgentServiceTier(rawValue: value) else { return value }
            return tier == .priority ? String(localized: "Priority") : ComposerModelBar.title(for: tier)
        }
        guard let effort = AgentReasoningEffort(rawValue: value) else { return value }
        return ComposerModelBar.title(for: effort)
    }

    private func refresh() {
        let values = isTier ? AgentServiceTier.allCases.map(\.rawValue) : AgentReasoningEffort.allCases.map(\.rawValue)
        let rows: [FormRow] = values.map { value in
            .checkmark(value, title: Self.optionTitle(value, isTier: isTier), selected: selected.contains(value)) { [weak self] in
                guard let self else { return }
                if !selected.insert(value).inserted { selected.remove(value) }
                changed?(selected)
                refresh()
            }
        }
        apply([
            FormSection("automatic", rows: [
                .checkmark("automatic", title: String(localized: "Automatic"), selected: selected.isEmpty) { [weak self] in
                    self?.selected.removeAll()
                    self?.changed?([])
                    self?.refresh()
                },
            ]),
            FormSection("choices", rows: rows),
        ])
    }
}
