import UIKit

/// A picker's choices in a page of the app's own: a model provider's models
/// grouped under the provider's name, or the reasoning levels and speeds a
/// model offers. Choosing a row closes the page and runs.
final class ComposerChoiceController: FormTableController {
    private let heading: String
    private var sections: [FormSection]
    private var isLoading = false
    private var failure: String?
    var onRetry: (() -> Void)?

    init(title: String, sections: [FormSection] = []) {
        heading = title
        self.sections = sections
        super.init()
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(title:sections:)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.backButtonDisplayMode = .minimal
        render()
    }

    func showChoices(from presenter: UIViewController) {
        presenter.view.endEditing(true)
        let navigation = SheetNavigationController(rootViewController: self)
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak navigation] _ in
            navigation?.dismiss(animated: true)
        })
        navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "Close")
        if presenter.traitCollection.horizontalSizeClass == .compact {
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.selectedDetentIdentifier = .medium
            navigation.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            navigation.sheetPresentationController?.prefersEdgeAttachedInCompactHeight = true
        } else {
            navigation.modalPresentationStyle = .formSheet
            navigation.holdPreferredContentSize(CGSize(width: 480, height: 420))
        }
        presenter.present(navigation, animated: true)
    }

    func update(sections: [FormSection]? = nil, loading: Bool = false, failure: String? = nil) {
        if let sections { self.sections = sections }
        isLoading = loading
        self.failure = failure
        guard isViewLoaded else { return }
        render()
    }

    private func render() {
        var shown = sections
        if isLoading {
            shown = shown.map { section in
                FormSection(
                    section.id + ".loading",
                    header: section.header,
                    footer: section.footer,
                    rows: section.rows.map { row in row.withEnabled(false) },
                )
            }
            shown.append(FormSection("status", rows: [.waiting("choice.loading", text: String(localized: "Loading…"))]))
        }
        if let failure {
            shown.append(FormSection(
                "failure",
                footer: failure,
                rows: [
                    .action("choice.retry", title: String(localized: "Retry")) { [weak self] in self?.onRetry?() },
                ],
            ))
        }
        if shown.isEmpty, !isLoading, failure == nil {
            shown.append(FormSection("empty", rows: [.value("choice.empty", title: String(localized: "No Choices"), detailColor: .secondaryLabel)]))
        }
        apply(shown, animatingDifferences: false)
    }
}

extension ComposerChoiceController {
    /// A row of choices, the one in use ticked. A tap closes the page, then runs.
    static func choose(_ id: String, title: String, subtitle: String? = nil, image: FormImage? = nil, selected: Bool, from page: UIViewController, handler: @escaping () -> Void) -> FormRow {
        .value(
            id,
            title: title,
            detail: subtitle,
            image: image, imageMaxSize: 24,
            detailColor: .secondaryLabel,
            detailLines: 1,
            accessory: selected ? .checkmark : .none,
            a11y: FormAccessibility(traits: selected ? [.button, .selected] : [.button]),
            onSelect: { [weak page] in
                page?.dismiss(animated: true) { handler() }
            },
        )
    }
}

private extension FormRow {
    /// The row as it reads while the page waits for its list: same text, not
    /// pickable and dimmed.
    func withEnabled(_ enabled: Bool) -> FormRow {
        guard case let .value(content) = kind, isSelectable || onSelect != nil else { return self }
        var next = FormRow.value(
            id,
            title: content.title,
            detail: content.detail,
            style: content.style,
            image: content.image,
            tint: content.imageTint,
            textColor: content.textColor,
            detailColor: content.detailColor,
            textLines: content.textLines,
            detailLines: content.detailLines,
            accessory: content.accessory,
            enabled: enabled,
        )
        next.isSelectable = enabled && isSelectable
        return next
    }
}
