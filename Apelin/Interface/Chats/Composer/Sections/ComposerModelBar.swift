import ApelinProtocol
import UIKit

/// The row under the draft, on the composer card: what the run may do, which
/// model answers it, how hard that model thinks, how full the context is and
/// whether it compacts itself — all on the left, in reading order; the plus
/// and the send on the right.
///
/// The left controls are icons rather than words, because the row is read at a
/// glance between typing and sending: a mark says whose model it is faster than
/// its name does, and the pill is the only one that needs a word.
final class ComposerModelBar: ComposerSectionView {
    let modePill = ComposerModePill()
    let workflowButton = UIButton(type: .system)

    static func workflowIcon(_ multi: Bool) -> UIImage? {
        let colors: [UIColor] = multi ? [.systemBlue, .systemPurple, .systemOrange] : [.systemBlue]
        return UIImage(systemName: multi ? "person.3.fill" : "person.fill",
                       withConfiguration: UIImage.SymbolConfiguration(paletteColors: colors))?
            .withRenderingMode(.alwaysOriginal)
    }

    /// The mark beside the workflow icon: one character so the row keeps its
    /// room, while VoiceOver reads the full mode name.
    private var workflowTitle = ""

    func setWorkflowMode(_ collaborative: Bool) {
        let title = collaborative ? String(localized: "Multi") : String(localized: "Single")
        let spoken = collaborative ? String(localized: "Multi-Model") : String(localized: "Single Model")
        workflowTitle = title
        workflowButton.setImage(Self.workflowIcon(collaborative), for: .normal)
        workflowButton.setTitle(title, for: .normal)
        workflowButton.accessibilityLabel = spoken
        workflowButton.tintColor = collaborative ? .tintColor : .secondaryLabel
        workflowButton.setTitleColor(workflowButton.tintColor, for: .normal)
        workflowButton.backgroundColor = collaborative ? UIColor.tintColor.withAlphaComponent(0.12) : .clear
        setNeedsLayout()
    }
    let modelButton = ComposerIconButton(symbolName: "cpu", label: String(localized: "Select Model"))
    private let effortButton = ComposerIconButton(symbolName: "sparkles", label: String(localized: "Reasoning Effort"))
    private let tierButton = ComposerIconButton(symbolName: "hare", label: String(localized: "Speed"))
    let usageButton = ComposerUsageButton()
    let branchButton = ComposerIconButton(symbolName: "arrow.triangle.branch", label: String(localized: "Branch"))
    let addButton = ComposerIconButton(symbolName: "plus", label: String(localized: "Add Attachment"))
    let sendButton = ComposerIconButton(symbolName: "arrow.up", label: String(localized: "Send"))

    var onModeChanged: ((ComposerMode) -> Void)?
    var onModelTapped: (() -> Void)?
    var onEffortTapped: (() -> Void)?
    var onTierTapped: (() -> Void)?
    var onContextTapped: (() -> Void)?
    var onAddTapped: (() -> Void)?
    var onSendTapped: (() -> Void)?
    var onStopTapped: (() -> Void)?

    /// Something would be sent: typed text or an attachment. What decides
    /// whether the send button draws as able.
    var hasContent = false {
        didSet {
            guard hasContent != oldValue else { return }
            updateSendButton()
            setNeedsLayout()
        }
    }

    private var cancelOutput: (() -> Void)?
    private var visible = true
    private var efforts: [AgentReasoningEffort] = []
    private var tiers: [AgentServiceTier] = []
    private var branchName: String?

    override func initializeViews() {
        super.initializeViews()
        for control in [modePill, modelButton, effortButton, tierButton, usageButton, branchButton, addButton, sendButton] {
            addSubview(control)
        }
        addSubview(workflowButton)
        workflowButton.showsMenuAsPrimaryAction = true
        workflowButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        workflowButton.layer.cornerRadius = 16
        setWorkflowMode(false)
        modePill.onChange = { [weak self] mode in
            self?.setNeedsLayout()
            self?.onModeChanged?(mode)
        }
        modelButton.tapAction = { [weak self] in self?.onModelTapped?() }
        effortButton.tapAction = { [weak self] in self?.onEffortTapped?() }
        tierButton.tapAction = { [weak self] in self?.onTierTapped?() }
        usageButton.tapAction = { [weak self] in self?.onContextTapped?() }
        addButton.tapAction = { [weak self] in self?.onAddTapped?() }
        sendButton.tapAction = { [weak self] in self?.tapSend() }

        sendButton.iconInset = (ComposerMetrics.Send.diameter - ComposerMetrics.Send.iconSize) / 2
        addButton.iconInset = sendButton.iconInset
        sendButton.fillColor = ComposerPalette.inert
        sendButton.iconView.tintColor = .secondaryLabel
        effortButton.iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)

        setControl(effortButton, visible: false)
        setControl(tierButton, visible: false)
        setControl(branchButton, visible: false)
        setModel(nil, model: nil)
        updateSendButton()
        setVisible(true)
    }

    /// The mark of the model that will answer, ported from Luros: whose model
    /// the name says it is, and the provider's own where the name says nothing
    /// — its artwork, or a plain symbol for a provider the bundle has none for.
    func setModel(_ provider: AgentProvider?, accountName: String? = nil, model: String?, groupName: String? = nil) {
        updateControls { [self] in
            if let groupName {
                modelButton.iconView.image = UIImage(systemName: "square.stack.3d.up.fill")?.withRenderingMode(.alwaysTemplate)
                modelButton.accessibilityLabel = String(localized: "Select Model")
                modelButton.accessibilityValue = groupName
                return
            }
            let mark = model.flatMap(ModelBrand.brand(for:))?.icon ?? provider?.icon
            if let mark {
                modelButton.iconView.image = mark.withRenderingMode(.alwaysOriginal)
            } else {
                modelButton.iconView.image = UIImage(systemName: "cpu")?.withRenderingMode(.alwaysTemplate)
            }
            modelButton.accessibilityLabel = String(localized: "Select Model")
            modelButton.accessibilityValue = [accountName, provider?.displayName, model]
                .compactMap { $0 }
                .joined(separator: ", ")
        }
    }

    @objc dynamic func setVisible(_ visible: Bool) {
        self.visible = visible
        handOver(visible: visible)
        updateControls { [self] in
            isHidden = !visible
            isUserInteractionEnabled = visible
            accessibilityElementsHidden = !visible
            preferredHeight = visible ? max(modePill.intrinsicContentSize.height, ComposerMetrics.Send.diameter) : 0
        }
        updateSendButton()
    }

    func setEfforts(_ efforts: [AgentReasoningEffort], selected: AgentReasoningEffort?) {
        self.efforts = efforts
        updateControls { [self] in
            setControl(effortButton, visible: !efforts.isEmpty)
            if let selected {
                effortButton.iconView.tintColor = ComposerPalette.effort(selected)
                effortButton.accessibilityValue = Self.title(for: selected)
            } else {
                effortButton.accessibilityValue = nil
            }
        }
    }

    func setTiers(_ tiers: [AgentServiceTier], selected: AgentServiceTier?) {
        self.tiers = tiers
        updateControls { [self] in
            setControl(tierButton, visible: !tiers.isEmpty)
            tierButton.iconView.tintColor = tiers.isEmpty ? .label : .tintColor
            tierButton.accessibilityValue = Self.title(for: selected)
        }
    }

    /// Without a branch there is no button.
    @objc dynamic func setBranch(_ name: String?) {
        guard name != branchName || (name != nil) != branchButton.isUserInteractionEnabled else { return }
        branchName = name
        updateControls { [self] in
            branchButton.accessibilityValue = name
            setControl(branchButton, visible: name != nil)
        }
    }

    func setContextUsage(_ usage: ChatContextUsage?) {
        guard usageButton.usage != usage else { return }
        updateControls { [self] in
            usageButton.set(usage)
        }
    }

    /// The panel under the row is open: the ring says so, and says a tap folds
    /// it again.
    @objc dynamic func setContextExpanded(_ expanded: Bool) {
        usageButton.setExpanded(expanded)
    }

    @objc dynamic func setOutputCancellation(_ cancel: (() -> Void)?) {
        cancelOutput = cancel
        updateSendButton()
    }

    /// The import panel is open: the plus draws as a close, so the same tap
    /// that opened it folds it away.
    @objc dynamic func setPanelOpen(_ open: Bool) {
        updateControls { [self] in
            addButton.change(symbolName: open ? "xmark" : "plus")
            addButton.accessibilityLabel = open ? String(localized: "Close") : String(localized: "Add Attachment")
        }
    }

    private func tapSend() {
        if cancelOutput != nil, !hasContent {
            cancelOutput?()
        } else {
            onSendTapped?()
        }
    }

    private func updateSendButton() {
        let stop = cancelOutput != nil && !hasContent
        let able = stop || hasContent
        sendButton.iconView.image = UIImage(systemName: stop ? "stop.fill" : "arrow.up")?
            .withRenderingMode(.alwaysTemplate)
        let fill = stop
            ? ComposerPalette.stop
            : (hasContent ? (cancelOutput != nil ? ComposerPalette.queued : ComposerPalette.send) : ComposerPalette.inert)
        sendButton.fillColor = fill
        sendButton.iconView.tintColor = able ? ComposerPalette.label(on: fill) : .secondaryLabel
        sendButton.isUserInteractionEnabled = able && visible
        if sendButton.isUserInteractionEnabled {
            sendButton.accessibilityTraits.remove(.notEnabled)
        } else {
            sendButton.accessibilityTraits.insert(.notEnabled)
        }
        sendButton.accessibilityLabel = stop
            ? String(localized: "Stop Generating")
            : String(localized: "Send")
        sendButton.accessibilityValue = nil
    }

    @objc private dynamic func setControl(_ control: UIButton, visible: Bool) {
        control.alpha = visible ? 1 : 0
        control.isUserInteractionEnabled = visible
        control.accessibilityElementsHidden = !visible
    }

    @objc private dynamic func updateControls(_ changes: @escaping () -> Void) {
        performAnimated { [self] in
            changes()
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    static func title(for effort: AgentReasoningEffort) -> String {
        switch effort {
        case .off: String(localized: "Off")
        case .minimal: String(localized: "Minimal")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Maximum")
        }
    }

    static func title(for tier: AgentServiceTier?) -> String {
        switch tier {
        case nil: String(localized: "Standard")
        case .priority: String(localized: "Fast")
        case .ultrafast: String(localized: "Ultrafast")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let sendSize = ComposerMetrics.Send.diameter
        let addSize = ComposerMetrics.Send.diameter
        let spacing = ComposerMetrics.Spacing.xs

        // The right pair keeps the row's end: the plus, then the send.
        let sendFrame = CGRect(x: bounds.width - sendSize, y: (bounds.height - sendSize) / 2, width: sendSize, height: sendSize)
        sendButton.frame = directionalFrame(sendFrame)
        let addFrame = CGRect(x: sendFrame.minX - spacing - addSize, y: sendFrame.minY, width: addSize, height: addSize)
        addButton.frame = directionalFrame(addFrame)
        addButton.iconInset = (addSize - ComposerMetrics.Send.iconSize) / 2
        // Reserve the workflow button before laying out optional controls.
        let end = addFrame.minX - spacing
        let title = workflowTitle
        let expanded = ceil((title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12, weight: .medium)]).width) + 38
        let width = expanded
        workflowButton.frame = directionalFrame(CGRect(x: end - width, y: (bounds.height - 32) / 2, width: width, height: 32))
        let maxRight = end - width - spacing

        // Reserve the ring before fitting optional controls, but keep its reading order.
        let ringSize = ComposerUsageButton.size
        let showsUsage = !usageButton.isHidden
        let beforeRing = maxRight - (showsUsage ? ringSize + spacing : 0)
        var limit = beforeRing
        var x: CGFloat = 0
        func place(_ control: UIView, desired: Bool, width: CGFloat, height: CGFloat, inset: CGFloat, y: CGFloat) {
            guard desired, x + width <= limit else {
                control.frame = .zero
                control.alpha = 0
                control.isUserInteractionEnabled = false
                control.accessibilityElementsHidden = true
                return
            }
            (control as? ComposerIconButton)?.iconInset = inset
            control.frame = directionalFrame(CGRect(x: x, y: y, width: width, height: height))
            control.alpha = 1
            control.isUserInteractionEnabled = true
            control.accessibilityElementsHidden = false
            x += width + spacing
        }

        // The left side reads in the order it is decided in: what the run may
        // do, which model answers, how hard it thinks, how fast, how full the
        // context is and whether it compacts itself.
        let pillSize = modePill.intrinsicContentSize
        let iconSize: CGFloat = 32
        let preferredIcons = iconSize + (efforts.isEmpty ? 0 : iconSize + spacing)
        let pillBudget = beforeRing - ComposerMetrics.Spacing.sm
        let pillWidth = min(pillSize.width, max(0, pillBudget), max(42, pillBudget - preferredIcons))
        modePill.frame = directionalFrame(CGRect(
            x: x,
            y: (bounds.height - pillSize.height) / 2,
            width: pillWidth,
            height: pillSize.height,
        ))
        x += pillWidth + ComposerMetrics.Spacing.sm

        let markSize = ComposerMetrics.Send.iconSize + 6
        let iconY = (bounds.height - iconSize) / 2
        place(modelButton, desired: true, width: iconSize, height: iconSize, inset: (iconSize - markSize) / 2, y: iconY)
        place(effortButton, desired: !efforts.isEmpty, width: iconSize, height: iconSize, inset: 4, y: iconY)
        place(tierButton, desired: !tiers.isEmpty, width: iconSize, height: iconSize, inset: 6, y: iconY)
        limit = maxRight
        place(usageButton, desired: showsUsage, width: ringSize, height: ringSize, inset: 0, y: (bounds.height - ringSize) / 2)
        place(branchButton, desired: branchName != nil, width: iconSize, height: iconSize, inset: 4, y: iconY)
    }
}
