import UIKit

/// The composer's text band: just the text, as tall as it is from one line to
/// 200 points, and placeholder when empty. The controls that go out with the
/// message live on the model row under it, in the same card.
class ComposerInputView: ComposerSectionView, UITextViewDelegate {
    let textView = TextEditorView()
    let gitButton = ComposerIconButton(symbolName: "arrow.triangle.branch", label: String(localized: "Git"))
    let rewriteButton = ComposerRewriteButton()
    var isBusy = false {
        didSet { if oldValue != isBusy { setNeedsLayout() } }
    }
    private let font = UIFont.preferredFont(forTextStyle: .body)
    private let maxTextHeight = ComposerMetrics.Input.maxHeight
    private let inset = ComposerMetrics.Input.inset
    private let placeholderLabel = UILabel()
    @objc dynamic var showsExpandedProcess = false {
        didSet {
            guard showsExpandedProcess != oldValue else { return }
            placeholderLabel.adjustsFontSizeToFitWidth = showsExpandedProcess
            placeholderLabel.minimumScaleFactor = 0.75
            placeholderLabel.text = showsExpandedProcess
                ? String(localized: "Long-press go-to-bottom to fold the process.")
                : String(localized: "Ask anything")
        }
    }

    var onImport: ((ComposerImportAction) -> Void)?
    var onBeginEditing: (() -> Void)?
    var onEndEditing: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onTextChanged: ((String) -> Void)?
    var onRecallLastMessage: (() -> Void)?

    var hasAttachments = false {
        didSet {
            guard hasAttachments != oldValue else { return }
            switchToRequiredStatus()
        }
    }

    private var textHeight: CGFloat = 0
    private var lastMeasuredWidth: CGFloat = 0

    override func initializeViews() {
        super.initializeViews()
        clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateReturnKeyType), name: .composerBehaviorChanged, object: nil)

        textView.font = font
        textView.delegate = self
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.textColor = .label
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineBreakMode = .byTruncatingTail
        textView.textContainer.lineFragmentPadding = .zero
        textView.clipsToBounds = false
        textView.onSubmit = { [weak self] in self?.onSubmit?() }
        textView.onRecallLastMessage = { [weak self] in self?.onRecallLastMessage?() }
        textView.onImagePasted = { [weak self] in self?.onImport?(.image($0)) }
        textView.onVideosPasted = { [weak self] in self?.onImport?(.drop($0)) }
        textView.onLargeTextPasted = { [weak self] in self?.onImport?(.text($0)) }

        let placeholder = String(localized: "Ask anything")
        placeholderLabel.text = placeholder
        placeholderLabel.font = font
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.isAccessibilityElement = false
        textView.accessibilityLabel = placeholder

        [textView, placeholderLabel, rewriteButton, gitButton].forEach(addSubview)
        rewriteButton.draftProvider = { [weak self] in
            guard let self, textView.markedTextRange == nil else { return "" }
            return textView.text ?? ""
        }
        updateReturnKeyType()
        syncTextHeight(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = inset.top
        let size = ComposerMetrics.Send.diameter
        rewriteButton.isHidden = isBusy || textView.text.isEmpty
        let gitX = bounds.width - size
        let y = max(0, top - 4)
        gitButton.frame = directionalFrame(CGRect(x: gitX, y: y, width: size, height: size))
        let rewriteX = gitX - size - 8
        rewriteButton.frame = directionalFrame(CGRect(x: rewriteX, y: y, width: size, height: size))
        let textWidth = max(0, (rewriteButton.isHidden ? gitX : rewriteX) - 10)
        textView.frame = CGRect(x: 0, y: top, width: textWidth, height: textHeight)
        placeholderLabel.frame = textView.frame
        placeholderLabel.alpha = textView.text.isEmpty ? 1 : 0
        mirrorForLayoutDirection([textView, placeholderLabel])

        if textView.bounds.width > 0, textView.bounds.width != lastMeasuredWidth {
            lastMeasuredWidth = textView.bounds.width
            syncTextHeight(animated: false)
        }
    }

    func set(text: String) {
        textView.text = text
        placeholderLabel.alpha = text.isEmpty ? 1 : 0
        syncTextHeight(animated: false)
        switchToRequiredStatus()
    }

    @objc dynamic func updateReturnKeyType() {
        textView.returnKeyType = ComposerBehavior.useConfirmationOnSend ? .default : .send
    }

    private func switchToRequiredStatus() {
        // The text band has no extra controls to swap in or out; kept so
        // callers that signal a content change still get a layout pass.
        setNeedsLayout()
    }

    private func syncTextHeight(animated: Bool) {
        let width = textView.bounds.width > 0 ? textView.bounds.width : max(0, bounds.width)
        let measured = width > 0
            ? textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            : font.lineHeight
        let height = ceil(min(max(measured, font.lineHeight), maxTextHeight))
        guard height != textHeight else { return }
        textHeight = height
        preferredHeight = max(height + inset.top + inset.bottom, ComposerMetrics.Input.minHeight)
        setNeedsLayout()
        if animated {
            doWithAnimation { [weak self] in self?.superview?.layoutIfNeeded() }
        }
    }

    private func notifyTextChange(_ text: String) {
        syncTextHeight(animated: true)
        onTextChanged?(text)
    }

    @objc dynamic func textViewDidBeginEditing(_ textView: UITextView) {
        onBeginEditing?()
        notifyTextChange(textView.text)
    }

    @objc dynamic func textViewDidEndEditing(_ textView: UITextView) {
        textView.attributedText = NSAttributedString(string: textView.text ?? "", attributes: [.font: font, .foregroundColor: UIColor.label])
        notifyTextChange(textView.text)
        onEndEditing?()
    }

    @objc dynamic func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.alpha = textView.text.isEmpty ? 1 : 0
        setNeedsLayout()
        if rewriteButton.isRewriting { rewriteButton.onCancel?() }
        notifyTextChange(textView.text)
    }

    @objc dynamic func textView(_ textView: UITextView, editMenuForTextIn _: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: suggestedActions + [
            UIAction(title: String(localized: "Insert New Line")) { _ in textView.insertText("\n") },
            UIAction(title: String(localized: "Paste as Attachment"), attributes: UIPasteboard.general.hasStrings ? [] : [.disabled]) { [weak self] _ in self?.onImport?(.paste) },
        ])
    }

    @objc dynamic func textView(_ textView: UITextView, shouldChangeTextIn _: NSRange, replacementText text: String) -> Bool {
        if text == "\n", !ComposerBehavior.useConfirmationOnSend {
            textView.resignFirstResponder()
            onSubmit?()
            return false
        }
        return true
    }

    class TextEditorView: UITextView {
        @objc dynamic var onSubmit: () -> Void = {}
        @objc dynamic var onRecallLastMessage: () -> Void = {}
        @objc dynamic var onImagePasted: (UIImage) -> Void = { _ in }
        @objc dynamic var onVideosPasted: ([NSItemProvider]) -> Void = { _ in }
        @objc dynamic var onLargeTextPasted: (String) -> Void = { _ in }

        override var keyCommands: [UIKeyCommand]? {
            var commands = [UIKeyModifierFlags.alternate, [], .command].map {
                UIKeyCommand(input: "\r", modifierFlags: $0, action: #selector(handleReturn(_:)))
            }
            if text?.isEmpty != false {
                commands.append(UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleUpArrow)))
            }
            return commands
        }

        @objc private dynamic func handleUpArrow() {
            guard text?.isEmpty != false else { return }
            onRecallLastMessage()
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            action == #selector(paste(_:)) ? true : super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if let image = UIPasteboard.general.image {
                onImagePasted(image)
                return
            }
            let videos = UIPasteboard.general.itemProviders.filter(ComposerAttachmentImport.isVideo)
            guard videos.isEmpty else {
                onVideosPasted(videos)
                return
            }
            if ComposerBehavior.pasteLargeTextContentAsFile, let text = UIPasteboard.general.string, text.count > ComposerBehavior.longPasteThreshold {
                onLargeTextPasted(text)
                return
            }
            super.paste(sender)
        }

        @objc private dynamic func handleReturn(_ command: UIKeyCommand) {
            if command.modifierFlags == .alternate || (command.modifierFlags.isEmpty && ComposerBehavior.useConfirmationOnSend) {
                insertText("\n")
            } else {
                onSubmit()
            }
        }
    }
}
