import ApelinProtocol
import UIKit

/// The row under the draft: permissions, workflow, model, effort and live output rate,
/// with attachments and send at the end.
///
/// The left controls are icons rather than words, because the row is read at a
/// glance between typing and sending: a mark says whose model it is faster than
/// its name does, and the pill is the only one that needs a word.
final class ComposerModelBar: ComposerSectionView {
    let modePill = ComposerModePill()
    let workflowButton = UIButton(type: .custom)
    private let outputRatePill = UIView()
    private let outputRateLabel = UILabel()

    static func workflowIcon(_ multi: Bool) -> UIImage? {
        // Paint each person independently, even on systems with single-layer symbols.
        guard let person = UIImage(systemName: "person.fill") else { return nil }
        return UIGraphicsImageRenderer(size: CGSize(width: 28, height: 22)).image { _ in
            if multi {
                person.withTintColor(.systemPurple, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: 12, y: 2, width: 16, height: 16))
            }
            person.withTintColor(.systemBlue, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: multi ? 0 : 4, y: multi ? 4 : 1, width: multi ? 18 : 20, height: multi ? 18 : 20))
        }.withRenderingMode(.alwaysOriginal)
    }

    func setWorkflowMode(_ collaborative: Bool) {
        modelButton.isEnabled = !collaborative
        modelButton.iconView.alpha = collaborative ? 0.35 : 1
        workflowButton.setImage(Self.workflowIcon(collaborative), for: .normal)
        workflowButton.accessibilityLabel = collaborative ? String(localized: "Multi-Model") : String(localized: "Single Model")
    }
    let modelButton = ComposerIconButton(symbolName: "cpu", label: String(localized: "Select Model"))
    private let effortButton = ComposerIconButton(symbolName: "sparkles", label: String(localized: "Reasoning Effort"))
    let usageButton = ComposerUsageButton()
    let addButton = ComposerIconButton(symbolName: "plus", label: String(localized: "Add Attachment"))
    let sendButton = ComposerIconButton(symbolName: "arrow.up", label: String(localized: "Send"))

    var onModeChanged: ((ComposerMode) -> Void)?
    var onModelTapped: (() -> Void)?
    var onEffortTapped: (() -> Void)?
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

    override func initializeViews() {
        super.initializeViews()
        for control in [modePill, workflowButton, modelButton, effortButton, usageButton, outputRatePill, addButton, sendButton] {
            addSubview(control)
        }
        outputRatePill.addSubview(outputRateLabel)
        outputRatePill.isUserInteractionEnabled = false
        outputRateLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        outputRateLabel.textColor = .secondaryLabel
        outputRateLabel.textAlignment = .center
        outputRateLabel.adjustsFontSizeToFitWidth = true
        outputRateLabel.minimumScaleFactor = 0.7
        outputRatePill.backgroundColor = .tertiarySystemFill
        outputRatePill.layer.cornerRadius = 12
        outputRatePill.layer.cornerCurve = .continuous
        outputRatePill.clipsToBounds = true
        outputRatePill.isHidden = true
        outputRateLabel.isAccessibilityElement = true
        outputRateLabel.accessibilityLabel = String(localized: "Estimated output in tokens per second")
        workflowButton.showsMenuAsPrimaryAction = true
        setWorkflowMode(false)
        modePill.onChange = { [weak self] mode in
            self?.setNeedsLayout()
            self?.onModeChanged?(mode)
        }
        modelButton.tapAction = { [weak self] in self?.onModelTapped?() }
        effortButton.tapAction = { [weak self] in self?.onEffortTapped?() }
        usageButton.tapAction = { [weak self] in self?.onContextTapped?() }
        addButton.tapAction = { [weak self] in self?.onAddTapped?() }
        sendButton.tapAction = { [weak self] in self?.tapSend() }

        sendButton.iconInset = (ComposerMetrics.Send.diameter - ComposerMetrics.Send.iconSize) / 2
        addButton.iconInset = sendButton.iconInset
        sendButton.fillColor = ComposerPalette.inert
        sendButton.iconView.tintColor = .secondaryLabel
        effortButton.iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)

        setControl(effortButton, visible: false)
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

    func setOutputRate(_ rate: Double?) {
        let value = rate.map { rate in
            rate == 0 ? "0" : rate.formatted(.number.precision(.fractionLength(rate < 100 ? 1 : 0)))
        }
        let text = value.map { "\($0) t/s" }
        guard outputRateLabel.text != text else { return }
        let visibilityChanged = (outputRateLabel.text == nil) != (text == nil)
        outputRateLabel.text = text
        outputRateLabel.accessibilityValue = value
        if visibilityChanged {
            outputRatePill.isHidden = text == nil || outputRatePill.bounds.isEmpty
            setNeedsLayout()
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

    var onBusyChanged: ((Bool) -> Void)?

    @objc dynamic func setOutputCancellation(_ cancel: (() -> Void)?) {
        cancelOutput = cancel
        onBusyChanged?(cancel != nil)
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
        let maxRight = addFrame.minX - spacing

        // Keep a stable slot before the plus so sampling never moves a tap target.
        let compact = maxRight < 224
        let workflowSize: CGFloat = compact ? 28 : 32
        let ringSize = ComposerUsageButton.size
        let pillMinimum: CGFloat = 42
        let gap = compact ? spacing : ComposerMetrics.Spacing.sm
        let step = compact ? spacing / 2 : spacing
        let iconCount: CGFloat = efforts.isEmpty ? 1 : 2
        let requiredSpace = gap + workflowSize + iconCount * spacing
        let minimum = pillMinimum + requiredSpace + 24 * iconCount
        let availableForStatus = maxRight - minimum
        let wantsRate = outputRateLabel.text != nil
        let minimumRateWidth: CGFloat = 44
        let minimumRateSpace = minimumRateWidth + step
        let usageSpace = ringSize + step
        // Keep both indicators where possible. On narrow rows an active rate
        // takes precedence; context usage gets its slot back when the run ends.
        let bothFit = availableForStatus >= minimumRateSpace + usageSpace
        let rateFits = availableForStatus >= minimumRateSpace
        let showsUsage = !usageButton.isHidden && availableForStatus >= usageSpace
            && (!wantsRate || !rateFits || bothFit)
        let ringSpace = showsUsage ? usageSpace : 0
        let rateWidth = min(56, availableForStatus - ringSpace - step)
        let showsRate = rateWidth >= minimumRateWidth
        let rateHeight: CGFloat = 24
        outputRatePill.frame = showsRate ? directionalFrame(CGRect(
            x: maxRight - rateWidth, y: (bounds.height - rateHeight) / 2, width: rateWidth, height: rateHeight,
        )) : .zero
        outputRateLabel.frame = showsRate ? outputRatePill.bounds.insetBy(dx: spacing, dy: 0) : .zero
        outputRatePill.isHidden = !showsRate || outputRateLabel.text == nil
        let beforeRate = maxRight - (showsRate ? rateWidth + step : 0)
        let beforeRing = beforeRate - ringSpace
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

        let pillSize = modePill.intrinsicContentSize
        let available = beforeRing - requiredSpace
        let iconSize = min(32, max(24, floor((available - pillMinimum) / iconCount)))
        let pillWidth = min(pillSize.width, max(0, available - iconCount * iconSize))
        modePill.frame = directionalFrame(CGRect(
            x: x,
            y: (bounds.height - pillSize.height) / 2,
            width: pillWidth,
            height: pillSize.height,
        ))
        x += pillWidth + gap
        place(workflowButton, desired: true, width: workflowSize, height: workflowSize, inset: 0, y: (bounds.height - workflowSize) / 2)

        let markSize = ComposerMetrics.Send.iconSize + 6
        let iconY = (bounds.height - iconSize) / 2
        place(modelButton, desired: true, width: iconSize, height: iconSize, inset: (iconSize - markSize) / 2, y: iconY)
        place(effortButton, desired: !efforts.isEmpty, width: iconSize, height: iconSize, inset: 4, y: iconY)
        x = min(x, beforeRate - ringSize)
        limit = beforeRate
        place(usageButton, desired: showsUsage, width: ringSize, height: ringSize, inset: 0, y: (bounds.height - ringSize) / 2)
    }
}
