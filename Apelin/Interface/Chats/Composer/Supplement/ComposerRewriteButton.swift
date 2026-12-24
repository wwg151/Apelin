import UIKit

final class ComposerRewriteButton: ComposerIconButton {
    var onRewrite: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var draftProvider: (() -> String)?
    var isRewriting = false {
        didSet { if isRewriting != oldValue { updateAppearance() } }
    }

    override init() {
        super.init()
        iconInset = (ComposerMetrics.Send.diameter - ComposerMetrics.Send.iconSize) / 2
        tapAction = { [weak self] in self?.tap() }
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("Use init()") }

    private func tap() {
        if isRewriting { onCancel?(); return }
        guard let draft = draftProvider?(), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onRewrite?(draft)
    }

    private func updateAppearance() {
        iconView.image = UIImage(systemName: isRewriting ? "stop.fill" : "wand.and.stars")?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = isRewriting ? .systemRed : .secondaryLabel
        accessibilityLabel = isRewriting ? String(localized: "Stop Rewriting") : String(localized: "Rewrite This Message")
    }
}

final class ComposerRewriteBar: UIView {
    private let label = UILabel()
    private let undoButton = UIButton(type: .system)
    var onUndo: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = String(localized: "Rewritten")
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        undoButton.setTitle(String(localized: "Undo"), for: .normal)
        undoButton.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        undoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        undoButton.addTarget(self, action: #selector(undoTapped), for: .primaryActionTriggered)
        undoButton.accessibilityLabel = String(localized: "Undo the Rewrite")
        addSubview(label)
        addSubview(undoButton)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("Use init(frame:)") }

    @objc private func undoTapped() { onUndo?() }

    var barHeight: CGFloat { max(label.font.lineHeight, undoButton.intrinsicContentSize.height) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = undoButton.intrinsicContentSize.width
        label.frame = directionalFrame(CGRect(x: 0, y: 0, width: max(0, bounds.width - width), height: bounds.height))
        undoButton.frame = directionalFrame(CGRect(x: bounds.width - width, y: 0, width: width, height: bounds.height))
    }
}
