import UIKit

enum ComposerButton {
    static func block(title: String, image: UIImage?, tint: UIColor = .label, border: UIColor = .label.withAlphaComponent(0.1)) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.cornerStyle = .fixed
        config.background.cornerRadius = 8
        config.background.strokeWidth = 1
        config.background.strokeColor = border
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        config.image = templateImage(image, side: 16)
        config.imagePadding = 8
        config.title = title
        config.titleLineBreakMode = .byTruncatingMiddle
        config.baseForegroundColor = tint
        config.titleTextAttributesTransformer = titleAttributes(font: .systemFont(ofSize: 14, weight: .semibold))
        let button = UIButton(configuration: config)
        button.updateConfiguration()
        return button
    }

    static func tile(title: String, icon: String, action: @escaping () -> Void) -> UIButton {
        let button = ImportTile(title: title, icon: icon)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private final class ImportTile: UIButton {
        private let iconView = UIImageView()
        private let caption = UILabel()

        init(title: String, icon: String) {
            super.init(frame: .zero)
            layer.cornerRadius = 16
            layer.cornerCurve = .continuous
            backgroundColor = .label.withAlphaComponent(0.05)
            iconView.contentMode = .scaleAspectFit
            iconView.tintColor = .label.withAlphaComponent(0.75)
            iconView.image = UIImage(named: icon)?.withRenderingMode(.alwaysTemplate)
            caption.text = title
            caption.textAlignment = .center
            caption.textColor = .secondaryLabel
            caption.font = .preferredFont(forTextStyle: .footnote)
            caption.adjustsFontForContentSizeCategory = true
            caption.adjustsFontSizeToFitWidth = true
            caption.minimumScaleFactor = 0.7
            addSubview(iconView)
            addSubview(caption)
            isAccessibilityElement = true
            accessibilityLabel = title
            accessibilityTraits = .button
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("Use init(title:icon:)") }

        override var isHighlighted: Bool {
            didSet {
                iconView.alpha = isHighlighted ? 0.4 : 1
                caption.alpha = iconView.alpha
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let labelHeight = min(bounds.height, max(32, caption.font.lineHeight + 12))
            let iconArea = bounds.height - labelHeight
            iconView.frame = CGRect(x: bounds.midX - 14, y: iconArea / 2 - 14, width: 28, height: 28)
            caption.frame = CGRect(x: 8, y: iconArea, width: max(0, bounds.width - 16), height: labelHeight)
        }
    }

    static func icon(_ iconName: String, label: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
        config.image = templateImage(UIImage(named: iconName), side: 26)
        config.baseForegroundColor = .label
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        button.addAction(UIAction { [weak button] _ in
            guard let button, !button.isHidden, button.alpha > 0 else { return }
            action()
        }, for: .primaryActionTriggered)
        return button
    }

    static func setIcon(_ iconName: String, on button: UIButton) {
        let image = templateImage(UIImage(named: iconName), side: 26)
        UIView.transition(with: button, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            button.configuration?.image = image
            button.updateConfiguration()
        }
    }

    static func titleAttributes(font: UIFont) -> UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer {
            var out = $0
            out.font = font
            return out
        }
    }

    private static func templateImage(_ image: UIImage?, side: CGFloat) -> UIImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(side / image.size.width, side / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }.withRenderingMode(.alwaysTemplate)
    }
}
