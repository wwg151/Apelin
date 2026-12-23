import UIKit

/// One of the composer's round icons: a symbol and a tap. It has no text, so
/// it carries the name VoiceOver reads, set with the symbol and changed with it.
class ComposerIconButton: UIButton {
    let iconView = UIImageView()

    var tapAction: () -> Void = {}

    var iconInset: CGFloat = 2 {
        didSet { setNeedsLayout() }
    }

    /// The fill behind the symbol, for a button that draws as a disc: a send,
    /// or a stop.
    var fillColor: UIColor? {
        didSet {
            fillView.isHidden = fillColor == nil
            fillView.backgroundColor = fillColor
        }
    }

    private let fillView = UIView()

    init() {
        super.init(frame: .zero)
        fillView.isUserInteractionEnabled = false
        fillView.isHidden = true
        fillView.layer.cornerCurve = .continuous
        addSubview(fillView)
        addSubview(iconView)
        iconView.tintColor = .label
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit

        addTarget(self, action: #selector(buttonAction), for: .primaryActionTriggered)
        addTarget(self, action: #selector(buttonAction), for: .touchUpInside)

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init()")
    }

    convenience init(iconName: String, label: String) {
        self.init()
        iconView.image = UIImage(named: iconName)?.withRenderingMode(.alwaysTemplate)
        accessibilityLabel = label
    }

    convenience init(symbolName: String, label: String) {
        self.init()
        iconView.image = UIImage(systemName: symbolName)?.withRenderingMode(.alwaysTemplate)
        accessibilityLabel = label
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 32, height: 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fillView.frame = bounds
        fillView.layer.cornerRadius = bounds.width / 2
        iconView.frame = bounds.insetBy(dx: iconInset, dy: iconInset)
    }

    private var isShown: Bool {
        !isHidden && alpha > 0 && isUserInteractionEnabled
    }

    private var trackingTap = false

    @objc private func buttonAction() {
        guard isShown, !trackingTap else { return }
        trackingTap = true
        DispatchQueue.main.async { [weak self] in self?.trackingTap = false }
        tapAction()
    }

    override var isHighlighted: Bool {
        didSet { iconView.alpha = isHighlighted ? 0.4 : 1 }
    }

    override func accessibilityActivate() -> Bool {
        guard isShown else { return false }
        tapAction()
        return true
    }

    func change(iconName: String) {
        UIView.transition(with: iconView, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            self.iconView.image = UIImage(named: iconName)?.withRenderingMode(.alwaysTemplate)
        }
    }

    func change(symbolName: String) {
        UIView.transition(with: iconView, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            self.iconView.image = UIImage(systemName: symbolName)?.withRenderingMode(.alwaysTemplate)
        }
    }
}
