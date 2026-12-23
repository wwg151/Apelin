import UIKit

/// The pill under the composer: what this run is allowed to do, tapped to
/// change it. Build, plan, automatic, in that order, wrapping round.
final class ComposerModePill: UIControl {
    private let label = UILabel()

    private(set) var mode: ComposerMode = .build {
        didSet { applyMode() }
    }

    /// Told after the pill changed itself, with the value it took.
    var onChange: ((ComposerMode) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        label.font = .systemFont(ofSize: 12, weight: .bold)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.isUserInteractionEnabled = false
        addSubview(label)

        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true

        isAccessibilityElement = true
        accessibilityTraits = .button
        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)

        applyMode()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(frame:)")
    }

    /// The setting of the conversation now on screen, without telling the
    /// delegate.
    func set(mode: ComposerMode) {
        guard self.mode != mode else { return }
        self.mode = mode
    }

    /// The widest the pill grows, whatever the language calls the mode.
    private static let maxWidth: CGFloat = 96

    override var intrinsicContentSize: CGSize {
        let height = max(label.font.lineHeight + ComposerMetrics.Spacing.sm, 24)
        let width = max(42, label.intrinsicContentSize.width + ComposerMetrics.Spacing.md * 2)
        return CGSize(width: ceil(min(width, Self.maxWidth)), height: ceil(height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: ComposerMetrics.Spacing.xs, dy: 2)
    }

    private func applyMode() {
        let colours = mode.pillColors
        backgroundColor = colours.fill
        label.textColor = colours.label
        label.text = mode.pillTitle
        accessibilityLabel = String(localized: "Run Mode")
        accessibilityValue = mode.pillTitle
        accessibilityHint = String(localized: "Changes what this run may do.")
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private var isTrackingTap = false

    @objc private func tapped() {
        guard !isTrackingTap else { return }
        isTrackingTap = true
        DispatchQueue.main.async { [weak self] in self?.isTrackingTap = false }
        mode = mode.next
        onChange?(mode)
    }

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.6 : 1
            if !isHighlighted, oldValue {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }
}
