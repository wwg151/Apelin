import ApelinProtocol
import UIKit

/// How full the conversation's context is, opened from the ring on the model
/// row, ported from Luros: a banner above the composer card with the bar the
/// agent's own compaction threshold is marked on, what is used against what
/// the model holds, and a button to compact now. A second tap on the ring
/// folds it away.
///
/// The figure is the last request's own input token count, the one the
/// provider reported, not a total for the conversation: a total grows without
/// ever falling when a compaction happens, and says nothing about the room
/// left.
final class ComposerContextPanel: ComposerSectionView {
    /// What the reader set in Settings ▸ Preferences: the share at which a
    /// conversation compacts itself, shown here as a percentage.
    static var compactionThresholdPercent: Int {
        Int((Preferences.compressionThreshold * 100).rounded())
    }

    private static let barHeight: CGFloat = 8

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let body = UIView()
    private let track = UIView()
    private let fill = UIView()
    private let fillGradient = CAGradientLayer()
    private let thresholdTick = UIView()
    private let usedLabel = UILabel()
    private let limitLabel = UILabel()
    private let thresholdLabel = UILabel()
    private let compactButton = UIButton(type: .system)

    private var usedTokens = 0
    private var limitTokens = 0
    private var compactEnabled = true
    private var isCompacting = false
    private var measuredWidth: CGFloat = 0
    private(set) var isExpanded = false

    /// Asked for when the compact button is tapped.
    var onCompact: (() -> Void)?

    override func initializeViews() {
        super.initializeViews()
        layer.cornerRadius = ComposerMetrics.Radius.lg
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / max(1, UIScreen.main.scale)
        layer.borderColor = UIColor.separator.cgColor
        clipsToBounds = true

        blur.isUserInteractionEnabled = false
        addSubview(blur)
        addSubview(body)

        track.layer.cornerRadius = Self.barHeight / 2
        track.layer.cornerCurve = .continuous
        track.backgroundColor = UIColor.separator.withAlphaComponent(0.4)
        track.clipsToBounds = true
        body.addSubview(track)

        fill.layer.cornerRadius = Self.barHeight / 2
        fill.layer.cornerCurve = .continuous
        fill.clipsToBounds = true
        Self.configureSpectrum(fillGradient)
        fill.layer.addSublayer(fillGradient)
        track.addSubview(fill)

        // The threshold, as a hairline standing on the bar rather than a
        // sentence about it: how close the fill is to compacting is read at a
        // glance, which is the reason to open this at all.
        thresholdTick.backgroundColor = UIColor.label.withAlphaComponent(0.55)
        track.addSubview(thresholdTick)

        usedLabel.font = Self.font(.footnote, weight: .semibold)
        usedLabel.textColor = .label
        usedLabel.adjustsFontForContentSizeCategory = true
        usedLabel.numberOfLines = 0
        body.addSubview(usedLabel)

        for label in [limitLabel, thresholdLabel] {
            label.font = .preferredFont(forTextStyle: .caption2)
            label.textColor = .secondaryLabel
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            body.addSubview(label)
        }

        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.image = Self.boltImage
        configuration.imagePadding = ComposerMetrics.Spacing.xs
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 6,
            leading: ComposerMetrics.Spacing.md,
            bottom: 6,
            trailing: ComposerMetrics.Spacing.md,
        )
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = Self.font(.caption1, weight: .semibold)
            return outgoing
        }
        compactButton.configuration = configuration
        compactButton.addTarget(self, action: #selector(compactTapped), for: .primaryActionTriggered)
        body.addSubview(compactButton)

        isHidden = true
        preferredHeight = 0
        updateText()
        updateGradientColors()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        updateGradientColors()
    }

    /// Configures a full-track green → yellow → orange → red spectrum; the fill
    /// view clips it to the current progress so colour transitions smoothly
    /// across every stage without discrete jumps.
    private static func configureSpectrum(_ gradient: CAGradientLayer) {
        gradient.locations = [0.0, 0.5, 0.78, 1.0]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
    }

    private func updateGradientColors() {
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let start = CGPoint(x: rtl ? 1 : 0, y: 0.5)
        let end = CGPoint(x: rtl ? 0 : 1, y: 0.5)
        let stops: [CGColor] = [
            UIColor.systemGreen,
            UIColor.systemYellow,
            UIColor.systemOrange,
            UIColor.systemRed,
        ].map { $0.resolvedColor(with: traitCollection).cgColor }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillGradient.startPoint = start
        fillGradient.endPoint = end
        fillGradient.colors = stops
        CATransaction.commit()
    }

    /// The width the panel is about to be given by the composer; a height
    /// measured before the first layout uses the screen's own.
    private var currentWidth: CGFloat {
        if measuredWidth > 0 { return measuredWidth }
        return max(0, superview?.bounds.width ?? UIScreen.main.bounds.width) - 20
    }

    func setWidth(_ width: CGFloat) {
        guard width > 0, abs(width - measuredWidth) > 0.5 else { return }
        measuredWidth = width
        if isExpanded {
            preferredHeight = height(for: width)
        }
    }

    private func height(for width: CGFloat) -> CGFloat {
        let contentWidth = max(0, width - ComposerMetrics.Spacing.md * 2)
        let button = compactButton.intrinsicContentSize
        let row = max(button.height, textColumnHeight(for: contentWidth - button.width - ComposerMetrics.Spacing.sm))
        return ComposerMetrics.Spacing.sm + Self.barHeight + ComposerMetrics.Spacing.sm + row + ComposerMetrics.Spacing.sm
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        isHidden = !expanded
        if expanded { updateText() }
        preferredHeight = expanded ? height(for: currentWidth) : 0
        setNeedsLayout()
    }

    func toggle() {
        setExpanded(!isExpanded)
    }

    func set(
        usedTokens: Int,
        limitTokens: Int,
        compactable: Bool,
        compacting: Bool,
    ) {
        self.usedTokens = usedTokens
        self.limitTokens = limitTokens
        compactEnabled = compactable
        isCompacting = compacting
        updateText()
        setNeedsLayout()
        if isExpanded {
            preferredHeight = height(for: currentWidth)
        }
    }

    private var fraction: Double? {
        guard limitTokens > 0 else { return nil }
        return min(1, max(0, Double(usedTokens) / Double(limitTokens)))
    }

    private func textColumnHeight(for width: CGFloat) -> CGFloat {
        [usedLabel, limitLabel, thresholdLabel].reduce(0) { total, label in
            guard !label.isHidden else { return total }
            return total + label.sizeThatFits(
                CGSize(width: max(0, width), height: .greatestFiniteMagnitude),
            ).height
        }
    }

    private func updateText() {
        let ratio = fraction

        usedLabel.text = String(localized: "\(Self.tokenText(usedTokens)) tokens used")
        if let ratio {
            limitLabel.text = String(
                localized: "Limit \(Self.tokenText(limitTokens)) (\(Int((ratio * 100).rounded()))%)",
            )
        } else {
            limitLabel.text = String(localized: "Context limit unknown")
        }
        thresholdLabel.text = Preferences.automaticCompression
            ? String(localized: "Auto-compacts at \(Self.compactionThresholdPercent)%")
            : nil
        thresholdLabel.isHidden = !Preferences.automaticCompression
        thresholdTick.isHidden = !Preferences.automaticCompression

        if ratio == nil {
            fillGradient.isHidden = true
            fill.backgroundColor = .tertiaryLabel
        } else {
            fillGradient.isHidden = false
            fill.backgroundColor = .clear
        }

        updateButton()
    }

    /// The action's three states: ready, busy, and not this conversation's to
    /// take — the same shape each time, so the panel does not jump.
    private func updateButton() {
        guard var configuration = compactButton.configuration else { return }
        let enabled = compactEnabled && !isCompacting

        configuration.showsActivityIndicator = isCompacting
        configuration.image = isCompacting ? nil : Self.boltImage
        configuration.title = isCompacting
            ? String(localized: "Compressing context")
            : String(localized: "Compact Now")
        configuration.baseBackgroundColor = enabled ? .tintColor : UIColor.tertiarySystemFill
        configuration.baseForegroundColor = enabled ? .white : .secondaryLabel
        compactButton.configuration = configuration
        compactButton.isUserInteractionEnabled = enabled
        compactButton.accessibilityLabel = isCompacting
            ? String(localized: "Compressing context")
            : String(localized: "Compact This Conversation Now")
        compactButton.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
    }

    private static var boltImage: UIImage? {
        UIImage(
            systemName: "bolt.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold),
        )
    }

    /// A text style's own size and scaling, at another weight: the system has
    /// no one-call answer for this, and a descriptor keeps Dynamic Type.
    private static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        let descriptor = base.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }

    private static func tokenText(_ tokens: Int) -> String {
        switch tokens {
        case 1_000_000_000...:
            String(format: "%.1fB", Double(tokens) / 1_000_000_000)
        case 1_000_000...:
            String(format: "%.1fM", Double(tokens) / 1_000_000)
        case 1_000...:
            String(format: "%.1fk", Double(tokens) / 1_000)
        default:
            String(tokens)
        }
    }

    @objc private func compactTapped() {
        guard compactEnabled, !isCompacting else { return }
        onCompact?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        let insetX = ComposerMetrics.Spacing.md
        let insetY = ComposerMetrics.Spacing.sm
        body.frame = CGRect(
            x: insetX,
            y: insetY,
            width: max(0, bounds.width - insetX * 2),
            height: max(0, bounds.height - insetY * 2),
        )
        layoutBody()
    }

    private func layoutBody() {
        let width = body.bounds.width
        guard width > 0 else { return }
        let ratio = fraction ?? 0
        let threshold = CGFloat(Self.compactionThresholdPercent) / 100

        track.frame = CGRect(x: 0, y: 0, width: width, height: Self.barHeight)
        fill.frame = directionalFrame(CGRect(x: 0, y: 0, width: width * ratio, height: Self.barHeight))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        fillGradient.frame = CGRect(
            x: rtl ? fill.bounds.width - width : 0,
            y: 0,
            width: width,
            height: Self.barHeight,
        )
        CATransaction.commit()
        thresholdTick.frame = directionalFrame(CGRect(
            x: max(0, min(width - 2, width * threshold - 1)),
            y: 0,
            width: 2,
            height: Self.barHeight,
        ))

        let buttonSize = compactButton.intrinsicContentSize
        let row = max(buttonSize.height, textColumnHeight(for: width - buttonSize.width - ComposerMetrics.Spacing.sm))
        let rowTop = track.frame.maxY + ComposerMetrics.Spacing.sm

        var y = rowTop
        let textWidth = max(0, width - buttonSize.width - ComposerMetrics.Spacing.sm)
        for label in [usedLabel, limitLabel, thresholdLabel] where !label.isHidden {
            let height = label.sizeThatFits(
                CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            ).height
            label.frame = CGRect(x: 0, y: y, width: textWidth, height: height)
            y = label.frame.maxY
        }

        compactButton.frame = directionalFrame(CGRect(
            x: width - buttonSize.width,
            y: rowTop + (row - buttonSize.height) / 2,
            width: buttonSize.width,
            height: buttonSize.height,
        ))
    }
}
