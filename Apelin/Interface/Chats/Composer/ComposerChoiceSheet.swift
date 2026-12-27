import SnapKit
import UIKit

/// A picker's choices in a sheet of the system's own, ported from Luros: on a
/// phone a card of the sheet's own height with a grabber, on a window wide
/// enough for one a form sheet. The model picker opens at half height and the
/// choices scroll inside it, so a provider listing twenty models opens the
/// card a provider listing two does, and the row above the keyboard does not
/// jump from one picker to the next.
///
/// A choice closes the sheet, then runs. Its rows are the composer's own: a
/// label over its detail with the circle that says which one is set, on the
/// fill the question's options use, so choosing a model reads like answering
/// a question.
final class ComposerChoiceSheet: UIViewController {
    struct Choice {
        var title: String
        var subtitle: String?
        var icon: UIImage?
        /// The one the row is set to, marked with a filled circle and spoken
        /// as selected.
        var isSelected: Bool
        var handler: () -> Void

        init(title: String, subtitle: String? = nil, icon: UIImage? = nil, isSelected: Bool, handler: @escaping () -> Void) {
            self.title = title
            self.subtitle = subtitle
            self.icon = icon
            self.isSelected = isSelected
            self.handler = handler
        }
    }

    /// Choices under a heading of their own, such as one provider's models.
    struct Group {
        var title: String?
        var choices: [Choice]

        init(title: String? = nil, choices: [Choice]) {
            self.title = title
            self.choices = choices
        }
    }

    /// The height the picker opens at, on a phone and on a card alike.
    static let height: CGFloat = 620

    private let heading: String
    let speedButton = UIButton(type: .system)
    private var groups: [Group]
    private var loading = false
    private var failure: String?
    var onRetry: (() -> Void)?
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retryButton = UIButton(type: .system)
    private let statusStack = UIStackView()
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    /// Each row with the height it asks for: a row sizes itself to its text,
    /// which needs the width it is given, and the stack asks before it has one.
    private var rows: [(row: ComposerChoiceRow, height: NSLayoutConstraint)] = []
    private static let margin: CGFloat = 16

    init(heading: String, groups: [Group]) {
        self.heading = heading
        self.groups = groups
        super.init(nibName: nil, bundle: nil)
        speedButton.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(heading:groups:)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        let titleLabel = UILabel()
        titleLabel.text = heading
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        let header = UIStackView(arrangedSubviews: [titleLabel, speedButton])
        header.alignment = .center
        header.spacing = 8
        speedButton.setContentHuggingPriority(.required, for: .horizontal)
        view.addSubview(header)

        stack.axis = .vertical
        stack.spacing = 8
        renderChoices()

        scrollView.alwaysBounceVertical = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        statusStack.axis = .vertical
        statusStack.alignment = .center
        statusStack.spacing = 8
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        retryButton.setTitle(String(localized: "Retry"), for: .normal)
        retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
        for item in [spinner, statusLabel, retryButton] { statusStack.addArrangedSubview(item) }
        view.addSubview(statusStack)
        updateStatus()

        header.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(Self.margin)
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide).inset(Self.margin)
        }
        statusStack.snp.makeConstraints { make in
            make.top.equalTo(header.snp.bottom)
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide).inset(Self.margin)
        }
        scrollView.snp.makeConstraints { make in
            make.top.equalTo(statusStack.snp.bottom).offset(12)
            make.leading.trailing.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        stack.snp.makeConstraints { make in
            make.top.equalTo(scrollView.contentLayoutGuide)
            make.bottom.equalTo(scrollView.contentLayoutGuide).offset(-Self.margin)
            make.leading.trailing.equalTo(scrollView.frameLayoutGuide).inset(Self.margin)
        }
    }

    func update(groups: [Group], loading: Bool = false, failure: String? = nil) {
        self.groups = groups
        self.loading = loading
        self.failure = failure
        guard isViewLoaded else { return }
        renderChoices()
        updateStatus()
        view.setNeedsLayout()
    }

    private func updateStatus() {
        statusLabel.text = failure ?? (loading ? String(localized: "Loading…") : nil)
        statusLabel.isHidden = statusLabel.text == nil
        retryButton.isHidden = failure == nil
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        spinner.isHidden = !loading
    }

    /// Keeps the choices already shown while a read is in flight or fails.
    func setLoading(_ loading: Bool, failure: String? = nil) {
        self.loading = loading
        self.failure = failure
        guard isViewLoaded else { return }
        renderChoices()
        updateStatus()
        view.setNeedsLayout()
    }

    private func renderChoices() {
        for child in stack.arrangedSubviews {
            stack.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        rows.removeAll()
        for group in groups {
            // A heading stands closer to the choices it names than to the ones
            // above it, so a provider's list reads as one block.
            if let title = group.title, !title.isEmpty {
                let label = UILabel()
                label.text = title
                label.font = .preferredFont(forTextStyle: .footnote)
                label.adjustsFontForContentSizeCategory = true
                label.textColor = .secondaryLabel
                label.numberOfLines = 0
                label.accessibilityTraits = .header
                if let previous = stack.arrangedSubviews.last {
                    stack.setCustomSpacing(16, after: previous)
                }
                stack.addArrangedSubview(label)
                stack.setCustomSpacing(4, after: label)
            }
            for choice in group.choices {
                let row = ComposerChoiceRow(title: choice.title, detail: choice.subtitle, icon: choice.icon, chosen: choice.isSelected)
                row.isEnabled = !loading && failure == nil
                if !row.isEnabled {
                    row.alpha = 0.55
                    row.accessibilityTraits.insert(.notEnabled)
                }
                let handler = choice.handler
                row.addAction(UIAction { [weak self] _ in
                    self?.dismiss(animated: true) { handler() }
                }, for: .touchUpInside)
                rows.append((row, fit(row)))
                stack.addArrangedSubview(row)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The width a row is given is the scroll view's less the margins, and
        // only the layout knows it.
        let width = scrollView.bounds.width - Self.margin * 2
        guard width > 0 else { return }
        for entry in rows {
            let height = ceil(entry.row.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            if abs(entry.height.constant - height) > 0.5 {
                entry.height.constant = height
            }
        }
    }

    /// The height `row` is held to, which `viewDidLayoutSubviews` keeps up to
    /// date: the stack asks for one before the row has a width to measure with.
    private func fit(_ row: ComposerChoiceRow) -> NSLayoutConstraint {
        let height = row.heightAnchor.constraint(equalToConstant: 44)
        height.priority = .required
        height.isActive = true
        return height
    }

    /// Presents `sheet` from `presenter`: a card of the sheet's own height on a
    /// phone, a form sheet of it on a window wide enough for one.
    static func present(_ sheet: ComposerChoiceSheet, from presenter: UIViewController, halfHeight: Bool = false) {
        // The card needs the bottom of the screen, which the keyboard is on.
        presenter.view.endEditing(true)
        if presenter.viewIfLoaded?.window?.traitCollection.horizontalSizeClass == .compact {
            sheet.modalPresentationStyle = .pageSheet
            if let controller = sheet.sheetPresentationController {
                controller.detents = halfHeight ? [.medium(), .large()] : [.custom(identifier: .init("choices")) { context in
                    min(context.maximumDetentValue, height)
                }]
                if halfHeight {
                    controller.selectedDetentIdentifier = .medium
                    controller.prefersScrollingExpandsWhenScrolledToEdge = false
                }
                controller.prefersGrabberVisible = true
                controller.prefersEdgeAttachedInCompactHeight = true
            }
        } else {
            sheet.modalPresentationStyle = .formSheet
            sheet.preferredContentSize = CGSize(width: 480, height: height)
        }
        presenter.present(sheet, animated: true)
    }
}

/// Shared by the picker and inline questions. The marker occupies the same
/// column before and after selection, independent of the symbol's image size.
final class ComposerChoiceRow: UIControl {
    enum Style {
        case picker, singleChoice, multipleChoice
    }

    private let style: Style
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let check = UIImageView()
    private let brand = UIImageView()
    private var brandSpace: CGFloat { brand.image == nil ? 0 : 36 }
    private let inset: UIEdgeInsets
    private static let checkSize: CGFloat = 22
    private static let checkSpace = checkSize + 10

    init(title: String, detail: String?, icon: UIImage?, chosen: Bool, style: Style = .picker) {
        self.style = style
        let vertical: CGFloat = style == .picker ? 12 : 8
        inset = UIEdgeInsets(top: vertical, left: 14, bottom: vertical, right: 14)
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = style == .picker ? 10 : 6
        layer.cornerCurve = .continuous

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.text = detail
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = style == .picker ? .secondaryLabel : .label
        detailLabel.numberOfLines = 0
        detailLabel.isHidden = detail?.isEmpty ?? true
        check.contentMode = .scaleAspectFit
        brand.image = icon
        brand.contentMode = .scaleAspectFit
        for view in [brand, check, titleLabel, detailLabel] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }

        isAccessibilityElement = true
        accessibilityLabel = [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        setChosen(chosen)
    }

    func setChosen(_ chosen: Bool) {
        let shape = style == .multipleChoice ? "square" : "circle"
        isSelected = chosen
        check.image = UIImage(systemName: chosen ? "checkmark.\(shape).fill" : shape)
        check.tintColor = style == .picker && !chosen ? .tertiaryLabel : .label
        accessibilityTraits = chosen ? [.button, .selected] : .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(title:detail:icon:chosen:style:)")
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    private func textWidth(for width: CGFloat) -> CGFloat {
        max(1, width - inset.left - inset.right - Self.checkSpace - brandSpace)
    }

    private func measureText(width: CGFloat) -> (title: CGFloat, detail: CGFloat, total: CGFloat) {
        let limit = CGSize(width: width, height: .greatestFiniteMagnitude)
        let title = ceil(titleLabel.sizeThatFits(limit).height)
        guard !detailLabel.isHidden else { return (title, 0, title) }
        let detail = ceil(detailLabel.sizeThatFits(limit).height)
        return (title, detail, title + 2 + detail)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let height = measureText(width: textWidth(for: size.width)).total
        return CGSize(width: size.width, height: max(44, height + inset.top + inset.bottom))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = textWidth(for: bounds.width)
        let (titleHeight, detailHeight, textHeight) = measureText(width: width)
        let y = style == .picker ? inset.top : (bounds.height - textHeight) / 2
        let x = inset.left + (brand.image == nil ? Self.checkSpace : brandSpace)
        titleLabel.frame = CGRect(x: x, y: y, width: width, height: titleHeight)
        brand.frame = CGRect(x: inset.left, y: (bounds.height - 26) / 2, width: 26, height: 26)
        check.frame = CGRect(
            x: brand.image == nil ? inset.left : bounds.width - inset.right - Self.checkSize,
            y: (style == .picker ? titleLabel.center.y : bounds.midY) - Self.checkSize / 2,
            width: Self.checkSize,
            height: Self.checkSize,
        )
        if !detailLabel.isHidden {
            detailLabel.frame = CGRect(x: x, y: titleLabel.frame.maxY + 2, width: width, height: detailHeight)
        }
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            for view in [brand, check, titleLabel, detailLabel] {
                view.frame.origin.x = bounds.width - view.frame.maxX
            }
        }
    }
}
