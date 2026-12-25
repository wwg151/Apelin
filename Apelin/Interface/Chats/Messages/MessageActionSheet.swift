import SnapKit
import UIKit

/// Luros's message sheet, using the grouped background on pre-glass systems.
final class MessageActionSheet: UIViewController {
    struct Action {
        var title: String
        var subtitle: String? = nil
        var symbol: String
        var destructive = false
        // A missing history operation must never look actionable.
        var handler: (() -> Void)? = nil
    }

    private let heading: String
    private let preview: String
    private let actions: [Action]
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private static let margin: CGFloat = 20

    init(title: String, preview: String, actions: [Action]) {
        heading = title
        self.preview = preview
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(title:preview:actions:)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if #available(iOS 26, *) {
            view.backgroundColor = .clear
        } else {
            view.backgroundColor = .systemGroupedBackground
        }
        stack.axis = .vertical
        stack.spacing = 8
        let titleLabel = UILabel()
        titleLabel.text = heading
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        stack.addArrangedSubview(titleLabel)
        if !preview.isEmpty {
            let previewLabel = UILabel()
            previewLabel.text = preview
            previewLabel.font = .preferredFont(forTextStyle: .subheadline)
            previewLabel.adjustsFontForContentSizeCategory = true
            previewLabel.textColor = .secondaryLabel
            previewLabel.numberOfLines = 2
            stack.addArrangedSubview(previewLabel)
        }
        stack.setCustomSpacing(16, after: stack.arrangedSubviews.last ?? titleLabel)
        for action in actions {
            stack.addArrangedSubview(button(for: action))
        }
        scrollView.alwaysBounceVertical = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        scrollView.snp.makeConstraints { make in
            make.edges.equalTo(view.safeAreaLayoutGuide)
        }
        stack.snp.makeConstraints { make in
            make.top.equalTo(scrollView.contentLayoutGuide).offset(24)
            make.bottom.equalTo(scrollView.contentLayoutGuide).offset(-16)
            make.leading.trailing.equalTo(scrollView.frameLayoutGuide).inset(Self.margin)
        }
    }

    private func button(for action: Action) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .large
        configuration.image = UIImage(systemName: action.symbol)
        configuration.imagePlacement = .leading
        configuration.imagePadding = 12
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        configuration.titleAlignment = .leading
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.subtitleLineBreakMode = .byWordWrapping
        let color: UIColor = action.handler == nil ? .tertiaryLabel : (action.destructive ? .systemRed : .label)
        configuration.baseForegroundColor = color
        configuration.attributedTitle = AttributedString(action.title, attributes: AttributeContainer([
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: color,
        ]))
        if let subtitle = action.subtitle {
            configuration.attributedSubtitle = AttributedString(subtitle, attributes: AttributeContainer([
                .font: UIFont.preferredFont(forTextStyle: .footnote),
                .foregroundColor: UIColor.secondaryLabel,
            ]))
        }
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        guard let handler = action.handler else {
            button.isEnabled = false
            return button
        }
        button.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true) { handler() }
        }, for: .touchUpInside)
        return button
    }

    private func contentHeight(width: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        let fitted = stack.systemLayoutSizeFitting(
            CGSize(width: max(width - Self.margin * 2, 1), height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return ceil(fitted.height) + 24 + 16
    }

    static func present(_ sheet: MessageActionSheet, from presenter: UIViewController) {
        let window = presenter.view.window
        let width = min(window?.bounds.width ?? 390, 540)
        if window?.traitCollection.horizontalSizeClass == .compact {
            sheet.modalPresentationStyle = .pageSheet
            if let controller = sheet.sheetPresentationController {
                controller.detents = [.custom(identifier: .init("content")) { [weak sheet] context in
                    guard let sheet else { return context.maximumDetentValue }
                    return min(context.maximumDetentValue, sheet.contentHeight(width: width))
                }]
                controller.prefersGrabberVisible = true
                controller.prefersEdgeAttachedInCompactHeight = true
            }
        } else {
            sheet.modalPresentationStyle = .formSheet
            sheet.preferredContentSize = CGSize(width: 480, height: sheet.contentHeight(width: 480))
        }
        presenter.present(sheet, animated: true)
    }
}
