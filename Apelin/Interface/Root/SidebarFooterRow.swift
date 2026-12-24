import SnapKit
import Then
import UIKit

/// The row at the foot of the sidebar, ported from Luros: a card the width of
/// the page holding the way out to Settings. It stays put while the pages
/// above scroll.
final class SidebarFooterRow: UIControl {
    private let action: () -> Void

    init(symbol: String, title: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .secondarySystemFill
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let icon = UIImageView(image: UIImage(systemName: symbol)).then {
            $0.tintColor = .label
            $0.contentMode = .scaleAspectFit
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        let label = UILabel().then {
            $0.text = title
            $0.font = UIFont.preferredFont(forTextStyle: .body)
            $0.textColor = .label
            $0.adjustsFontForContentSizeCategory = true
        }
        let chevron = UIImageView(image: UIImage(systemName: "chevron.forward")).then {
            $0.tintColor = .tertiaryLabel
            $0.contentMode = .scaleAspectFit
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        [icon, label, chevron].forEach(addSubview)
        icon.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(14)
            make.centerY.equalToSuperview()
            make.size.equalTo(20)
        }
        label.snp.makeConstraints { make in
            make.leading.equalTo(icon.snp.trailing).offset(10)
            make.top.bottom.equalToSuperview().inset(13)
            make.trailing.lessThanOrEqualTo(chevron.snp.leading).offset(-8)
        }
        chevron.snp.makeConstraints { make in
            make.trailing.equalToSuperview().offset(-14)
            make.centerY.equalToSuperview()
            make.size.equalTo(14)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(symbol:title:action:)")
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .secondarySystemFill
    }
}
