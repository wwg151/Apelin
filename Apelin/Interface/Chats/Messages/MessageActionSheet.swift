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

/// Editing changes the text only. The session keeps the message's attachments.
final class EditMessageSheet: UIViewController, UITextViewDelegate, UIAdaptivePresentationControllerDelegate {
    private static let limit = 200_000
    private let original: String
    private let hasAttachments: Bool
    private let onSave: (String) async throws -> Void
    private var onCancel: (() -> Void)?
    private let editor = UITextView()
    private let counter = UILabel()
    @objc private dynamic var saving = false

    init(text: String, hasAttachments: Bool, onSave: @escaping (String) async throws -> Void, onCancel: @escaping () -> Void) {
        original = text
        self.hasAttachments = hasAttachments
        self.onSave = onSave
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("Use init(text:hasAttachments:onSave:onCancel:)") }

    @objc dynamic func presentEditor(from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        if presenter.traitCollection.horizontalSizeClass == .compact {
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            navigation.sheetPresentationController?.prefersEdgeAttachedInCompactHeight = true
        } else {
            navigation.modalPresentationStyle = .formSheet
            navigation.preferredContentSize = CGSize(width: 540, height: 420)
        }
        navigation.presentationController?.delegate = self
        presenter.present(navigation, animated: true)
        if navigation.presentingViewController == nil { releaseHold() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Edit Message")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(cancelEditing))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Save"), style: .done, target: self, action: #selector(saveEditing))
        view.backgroundColor = .systemBackground
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.accessibilityLabel = title
        editor.text = original
        editor.delegate = self
        editor.keyboardDismissMode = .interactive
        editor.backgroundColor = .clear
        counter.font = .preferredFont(forTextStyle: .footnote)
        counter.adjustsFontForContentSizeCategory = true
        counter.textAlignment = .right
        counter.numberOfLines = 0
        view.addSubview(editor)
        view.addSubview(counter)
        editor.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(8)
            make.leading.trailing.equalTo(view.layoutMarginsGuide)
            make.bottom.equalTo(counter.snp.top).offset(-8)
        }
        counter.snp.makeConstraints { make in
            make.leading.trailing.equalTo(view.layoutMarginsGuide)
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top).offset(-8)
        }
        updateControls()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !saving { editor.becomeFirstResponder() }
    }

    @objc dynamic func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard !saving else { return false }
        // UTF-16 is a cheap upper bound, not the character count. Never split
        // a composed character or truncate a paste to make it fit.
        let text = textView.text ?? ""
        let limit = Self.limit
        if replacement.isEmpty || textView.markedTextRange != nil || text.utf16.count - range.length + replacement.utf16.count <= limit {
            return true
        }
        guard let selection = Range(range, in: text) else { return false }
        let count = text.replacingCharacters(in: selection, with: replacement).count
        guard count > limit, count >= text.count else { return true }
        presentNotice(title: "Unable to Save Message", message: String(localized: "Messages can contain up to \(limit) characters."))
        return false
    }

    @objc dynamic func textViewDidChange(_: UITextView) {
        updateControls()
    }

    @objc private dynamic func updateControls() {
        let text = editor.text ?? ""
        let count = text.count
        let limit = Self.limit
        counter.text = "\(count.formatted())/\(limit.formatted())"
        counter.accessibilityLabel = String(localized: "\(count) of \(limit) characters")
        counter.textColor = count > limit ? .systemRed : .secondaryLabel
        let valid = count <= limit && text != original && (hasAttachments || text.contains { !$0.isWhitespace })
        navigationItem.rightBarButtonItem?.isEnabled = valid && !saving && editor.markedTextRange == nil
        navigationItem.leftBarButtonItem?.isEnabled = !saving
        navigationController?.isModalInPresentation = saving
        editor.isEditable = !saving
    }

    @objc private dynamic func saveEditing() {
        guard !saving, onCancel != nil else { return }
        updateControls()
        guard navigationItem.rightBarButtonItem?.isEnabled == true else { return }
        let text = editor.text ?? ""
        saving = true
        updateControls()
        Task {
            do {
                try await onSave(text)
                // A successful edit releases the hold on the host.
                onCancel = nil
                dismiss(animated: true)
            } catch {
                saving = false
                updateControls()
                presentNotice(title: "Unable to Save Message", message: error.readableMessage) { [weak self] in
                    self?.editor.becomeFirstResponder()
                }
            }
        }
    }

    @objc private dynamic func cancelEditing() {
        guard !saving, onCancel != nil else { return }
        dismiss(animated: true) { self.releaseHold() }
    }

    @objc dynamic func presentationControllerDidDismiss(_: UIPresentationController) {
        releaseHold()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A parent can dismiss the whole stack without a presentation delegate call.
        if isBeingDismissed || navigationController?.isBeingDismissed == true { releaseHold() }
    }

    @objc private dynamic func releaseHold() {
        guard !saving, let cancel = onCancel else { return }
        onCancel = nil
        cancel()
    }
}
