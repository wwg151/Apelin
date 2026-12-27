import ApelinCore
import ApelinProtocol
import UIKit

/// The composer at the foot of a conversation: its bands stacked top to
/// bottom on one rounded ground — attachments above the text band, the model
/// row on the same ground under it — the whole as tall as they want. The
/// to-do banner sits above the card and pushes it down; the import panel sits
/// below it.
class ComposerView: ComposerSectionView {
    let approvalSection = ComposerApprovalSection()
    let reviewSection = ComposerReviewSection()
    let modelBar = ComposerModelBar()
    let queuePanel = ComposerQueuePanel()
    let todoPanel = ComposerTodoPanel()
    /// What the context has left, opened from the ring on the model row. It
    /// sits above the card and closes on a second tap of the ring, as Luros's
    /// does.
    let contextPanel = ComposerContextPanel()
    let spacing: CGFloat = 10
    /// What the context panel's button asks for.
    var onCompactContext: (() -> Void)?
    private var isLayingOut = false
    private var wasCompacting = false
    private var revealedForCompaction = false
    weak var delegate: Delegate?

    private let inputEditor = ComposerInputView()
    var rewriteButton: ComposerRewriteButton { inputEditor.rewriteButton }
    private let rewriteBar = ComposerRewriteBar()
    private var undoDraft: (original: String, rewritten: String)? {
        didSet { setNeedsLayout() }
    }

    func applyRewrite(original: String, rewritten: String) {
        guard inputEditor.textView.markedTextRange == nil, draft.text == original, original != rewritten else { return }
        inputEditor.set(text: rewritten)
        undoDraft = (original, rewritten)
        publishNewEditorStatus()
    }

    private func undoRewrite() {
        guard let undoDraft, inputEditor.textView.markedTextRange == nil, draft.text == undoDraft.rewritten else { return }
        if rewriteButton.isRewriting { rewriteButton.onCancel?() }
        inputEditor.set(text: undoDraft.original)
        self.undoDraft = nil
        publishNewEditorStatus()
    }

    @objc dynamic func setExpandedProcess(_ expanded: Bool) {
        inputEditor.showsExpandedProcess = expanded
    }
    private let attachmentsBar = ComposerAttachmentsBar()
    @objc dynamic func closeControlPanel() {
        controlPanel.close()
    }

    private let controlPanel = ComposerControlPanel()
    private var currentDraft = ComposerDraft()
    private let dropContainer = DropView()
    @objc private dynamic var submissionID: UUID?
    @objc private dynamic lazy var fittingHeightConstraint = heightAnchor.constraint(equalToConstant: 0)

    private let cardView: UIView = {
        if #available(iOS 26, *) {
            let glass = UIGlassEffect()
            glass.isInteractive = true
            let view = UIVisualEffectView(effect: glass)
            view.clipsToBounds = true
            return view
        }
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        blur.clipsToBounds = true
        blur.isUserInteractionEnabled = false
        return blur
    }()

    @objc override dynamic func initializeViews() {
        super.initializeViews()
        fittingHeightConstraint.priority = .defaultHigh
        fittingHeightConstraint.isActive = true

        [cardView, approvalSection, reviewSection, attachmentsBar, inputEditor, modelBar, controlPanel, todoPanel, queuePanel, contextPanel, dropContainer].forEach(addSubview)
        for view in [cardView, dropContainer] {
            view.layer.cornerRadius = ComposerMetrics.Radius.ground
            view.layer.cornerCurve = .continuous
        }
        dropContainer.clipsToBounds = true
        dropContainer.addInteraction(UIDropInteraction(delegate: self))

        addSubview(rewriteBar)
        rewriteBar.isHidden = true
        rewriteBar.onUndo = { [weak self] in self?.undoRewrite() }
        modelBar.onBusyChanged = { [weak self] busy in
            guard let self else { return }
            inputEditor.isBusy = busy
            if busy, rewriteButton.isRewriting { rewriteButton.onCancel?() }
        }
        inputEditor.onImport = { [weak self] in self?.delegate?.onComposerImport($0) }
        controlPanel.onImport = { [weak self] action in
            guard let self else { return }
            controlPanel.close()
            delegate?.onComposerImport(action)
        }
        inputEditor.onBeginEditing = { [weak self] in
            guard let self else { return }
            controlPanel.close()
            todoPanel.holdFolded(true)
            delegate?.onComposerBeginEditing()
        }
        inputEditor.onEndEditing = { [weak self] in
            self?.todoPanel.holdFolded(false)
        }
        inputEditor.onSubmit = { [weak self] in self?.submitValues() }
        inputEditor.onRecallLastMessage = { [weak self] in self?.delegate?.onComposerRecallLastMessage() }
        inputEditor.onTextChanged = { [weak self] text in
            guard let self else { return }
            if let undoDraft, text != undoDraft.rewritten { self.undoDraft = nil }
            dropContainer.backgroundColor = .clear
            modelBar.hasContent = !text.isEmpty || !currentDraft.attachments.isEmpty
            publishNewEditorStatus()
            if text.isEmpty {
                controlPanel.close()
            }
        }
        controlPanel.onOpenChanged = { [weak self] open in
            guard let self else { return }
            modelBar.setPanelOpen(open)
            setNeedsLayout()
        }
        attachmentsBar.onRemove = { [weak self] id in
            guard let self else { return }
            currentDraft.attachments.removeAll { $0.id == id }
            attachmentsBar.show(currentDraft.attachments)
            modelBar.hasContent = !inputEditor.textView.text.isEmpty || !currentDraft.attachments.isEmpty
            publishNewEditorStatus()
        }
        attachmentsBar.onPreview = { [weak self] in self?.delegate?.onComposerPreviewAttachment($0) }

        modelBar.onAddTapped = { [weak self] in
            guard let self else { return }
            endEditing(true)
            controlPanel.toggle()
        }
        modelBar.onSendTapped = { [weak self] in self?.submitValues() }
        modelBar.onContextTapped = { [weak self] in self?.toggleContextPanel() }
        contextPanel.onCompact = { [weak self] in self?.onCompactContext?() }
        inputEditor.hasAttachments = !currentDraft.attachments.isEmpty
        subviewHeightDidChange()
    }

    /// Opens or folds the context banner, telling the composer to lay out the
    /// height it takes.
    @objc dynamic func toggleContextPanel() {
        revealedForCompaction = false
        contextPanel.setWidth(max(0, bounds.width - spacing * 2))
        contextPanel.setExpanded(!contextPanel.isExpanded)
        modelBar.setContextExpanded(contextPanel.isExpanded)
        setNeedsLayout()
    }

    func setContext(_ usage: ChatContextUsage?, compactable: Bool, compacting: Bool) {
        modelBar.setContextUsage(usage)
        if usage == nil, !compacting {
            wasCompacting = false
            revealedForCompaction = false
            contextPanel.setExpanded(false)
            modelBar.setContextExpanded(false)
            return
        }
        contextPanel.set(
            usedTokens: usage?.tokens ?? 0,
            limitTokens: usage?.window ?? 0,
            compactable: compactable,
            compacting: compacting,
        )
        guard wasCompacting != compacting else { return }
        wasCompacting = compacting
        if compacting, !contextPanel.isExpanded {
            revealedForCompaction = true
            contextPanel.setWidth(max(0, bounds.width - spacing * 2))
            contextPanel.setExpanded(true)
            modelBar.setContextExpanded(contextPanel.isExpanded)
        } else if !compacting, revealedForCompaction {
            revealedForCompaction = false
            contextPanel.setExpanded(false)
            modelBar.setContextExpanded(contextPanel.isExpanded)
        }
        setNeedsLayout()
    }

    /// During a layout pass a changed subview height only asks for another
    /// one, so measuring the banner cannot re-enter the layout it is part of.
    @objc override dynamic func subviewHeightDidChange() {
        if isLayingOut {
            setNeedsLayout()
        } else {
            super.subviewHeightDidChange()
        }
    }

    @objc override dynamic func preferredHeightDidChange() {
        super.preferredHeightDidChange()
        guard fittingHeightConstraint.constant != preferredHeight else { return }
        fittingHeightConstraint.constant = preferredHeight
        hostingViewController?.view.layoutIfNeeded()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        isLayingOut = true
        defer { isLayingOut = false }
        super.layoutSubviews()
        let presenting = approvalSection.isPresentingRequest
        let reviewing = reviewSection.preferredHeight > 0 && !presenting
        for band in [attachmentsBar, inputEditor, modelBar] {
            band.alpha = presenting || reviewing ? 0 : 1
            band.isUserInteractionEnabled = !presenting && !reviewing
            band.accessibilityElementsHidden = presenting || reviewing
        }

        let width = bounds.width - spacing * 2
        var y = spacing
        if todoPanel.preferredHeight > 0 {
            todoPanel.isHidden = false
            todoPanel.frame = directionalFrame(CGRect(x: spacing, y: y, width: width, height: todoPanel.preferredHeight))
            y = todoPanel.frame.maxY + spacing
        } else {
            todoPanel.isHidden = true
        }

        queuePanel.isHidden = queuePanel.preferredHeight == 0
        if !queuePanel.isHidden {
            queuePanel.frame = directionalFrame(CGRect(x: spacing, y: y, width: width, height: queuePanel.preferredHeight))
            y = queuePanel.frame.maxY + spacing
        }

        contextPanel.isHidden = presenting || !contextPanel.isExpanded
        if !presenting, contextPanel.isExpanded {
            contextPanel.setWidth(width)
            if contextPanel.preferredHeight > 0 {
                contextPanel.frame = directionalFrame(CGRect(x: spacing, y: y, width: width, height: contextPanel.preferredHeight))
                y = contextPanel.frame.maxY + spacing
            }
        }

        rewriteBar.isHidden = presenting || undoDraft == nil
        if !rewriteBar.isHidden {
            rewriteBar.frame = CGRect(x: spacing, y: y, width: width, height: rewriteBar.barHeight)
            y = rewriteBar.frame.maxY + spacing
        }
        let cardTop = y
        let horizontal = ComposerMetrics.Input.inset.left
        let bottomRoom = ComposerMetrics.Input.inset.bottom
        if presenting {
            approvalSection.setWidth(approvalWidth)
            let height = approvalSection.preferredHeight
            cardView.frame = CGRect(x: spacing, y: cardTop, width: width, height: height)
            approvalSection.frame = CGRect(x: spacing + ChatMarkdownView.blockSpacing, y: cardTop, width: approvalWidth, height: height)
            reviewSection.frame = .zero
            dropContainer.frame = cardView.frame
        } else if reviewing {
            reviewSection.setWidth(approvalWidth)
            let height = reviewSection.preferredHeight
            cardView.frame = CGRect(x: spacing, y: cardTop, width: width, height: height)
            reviewSection.frame = CGRect(x: spacing + ChatMarkdownView.blockSpacing, y: cardTop, width: approvalWidth, height: height)
            dropContainer.frame = cardView.frame
        } else {
            reviewSection.frame = .zero
            var innerY = cardTop
            let innerWidth = max(0, width - horizontal * 2)
            if attachmentsBar.preferredHeight > 0 {
                attachmentsBar.isHidden = false
                attachmentsBar.frame = directionalFrame(CGRect(x: spacing, y: innerY, width: width, height: attachmentsBar.preferredHeight))
                innerY = attachmentsBar.frame.maxY + spacing
            } else {
                attachmentsBar.isHidden = true
            }
            inputEditor.frame = directionalFrame(CGRect(x: spacing + horizontal, y: innerY, width: innerWidth, height: inputEditor.preferredHeight))
            innerY = inputEditor.frame.maxY
            if modelBar.preferredHeight > 0 {
                modelBar.frame = directionalFrame(CGRect(
                    x: spacing + horizontal,
                    y: innerY - bottomRoom,
                    width: innerWidth,
                    height: modelBar.preferredHeight,
                ))
                innerY = modelBar.frame.maxY + bottomRoom
            }
            cardView.frame = CGRect(x: spacing, y: cardTop, width: width, height: innerY - cardTop)
            dropContainer.frame = cardView.frame
        }

        var bottom = cardView.frame.maxY
        if controlPanel.preferredHeight > 0, !presenting {
            controlPanel.isHidden = false
            controlPanel.frame = directionalFrame(CGRect(x: spacing, y: bottom + spacing, width: width, height: controlPanel.preferredHeight))
            bottom = controlPanel.frame.maxY
        } else {
            controlPanel.isHidden = true
        }
        preferredHeight = bottom + spacing
    }

    private var approvalWidth: CGFloat {
        max(0, bounds.width - 2 * (spacing + ChatMarkdownView.blockSpacing))
    }

    func showApproval(_ message: ChatMessage?) {
        if message != nil {
            // show() measures before the first presentation layout assigns a frame.
            approvalSection.setWidth(approvalWidth)
            inputEditor.endEditing(true)
            controlPanel.close()
            contextPanel.setExpanded(false)
            modelBar.setContextExpanded(contextPanel.isExpanded)
        }
        approvalSection.show(message)
        let reviewing = reviewSection.preferredHeight > 0 && message == nil
        todoPanel.holdFolded(message != nil || reviewing)
        modelBar.setVisible(message == nil && !reviewing)
        setNeedsLayout()
    }

    func showReview(_ status: WorkflowStatus?, draft: WorkflowReviewDraft?) {
        let visible = status?.phase == "decision" && draft != nil
        if visible {
            reviewSection.setWidth(approvalWidth)
            inputEditor.endEditing(true)
            controlPanel.close()
            contextPanel.setExpanded(false)
            modelBar.setContextExpanded(contextPanel.isExpanded)
        }
        reviewSection.show(status, draft: draft)
        let showingApproval = approvalSection.isPresentingRequest
        todoPanel.holdFolded(showingApproval || visible)
        modelBar.setVisible(!visible && !showingApproval)
        setNeedsLayout()
    }

    func setRunMode(_ mode: ComposerMode) {
        modelBar.modePill.set(mode: mode)
        modelBar.setNeedsLayout()
    }

    func setTodo(_ list: TodoList, for sessionID: String?) {
        todoPanel.show(list, for: sessionID)
        setNeedsLayout()
    }

    var draft: ComposerDraft {
        var draft = currentDraft
        draft.text = inputEditor.textView.text ?? ""
        return draft
    }

    func restore(draft: ComposerDraft) {
        submissionID = nil
        applyDraft(draft)
    }

    private func applyDraft(_ draft: ComposerDraft) {
        if rewriteButton.isRewriting { rewriteButton.onCancel?() }
        undoDraft = nil
        currentDraft = draft
        attachmentsBar.show(draft.attachments)
        inputEditor.hasAttachments = !draft.attachments.isEmpty
        controlPanel.close()
        inputEditor.set(text: draft.text)
        modelBar.hasContent = !draft.text.isEmpty || !draft.attachments.isEmpty
    }

    @objc dynamic func beginEditing() {
        guard !approvalSection.isPresentingRequest else { return }
        inputEditor.textView.becomeFirstResponder()
    }

    func insertAttachment(_ attachment: ComposerAttachment) {
        currentDraft.attachments.append(attachment)
        attachmentsBar.show(currentDraft.attachments)
        modelBar.hasContent = !inputEditor.textView.text.isEmpty || !currentDraft.attachments.isEmpty
        publishNewEditorStatus()
    }

    @objc dynamic func submitValues() {
        guard let draft = draft.submission, submissionID == nil, let delegate else { return }
        let id = UUID()
        submissionID = id
        delegate.onComposerSubmit(draft: draft) { [weak self] in
            guard let self, submissionID == id else { return }
            submissionID = nil
        }
        if submissionID == id {
            applyDraft(ComposerDraft())
            inputEditor.endEditing(true)
            setNeedsLayout()
            publishNewEditorStatus()
        }
    }

    @objc dynamic func publishNewEditorStatus() {
        inputEditor.hasAttachments = !currentDraft.attachments.isEmpty
        delegate?.onComposerUpdateDraft(draft)
    }

    private final class DropView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard bounds.contains(point) else { return super.hitTest(point, with: event) }
            return event.map { NSStringFromClass(type(of: $0)) == "UIDragEvent" } == true ? self : nil
        }
    }
}

extension ComposerView {
    protocol Delegate: AnyObject {
        func onComposerSubmit(draft: ComposerDraft, completion: @escaping @MainActor () -> Void)
        func onComposerUpdateDraft(_ draft: ComposerDraft)
        func onComposerBeginEditing()
        func onComposerImport(_ action: ComposerImportAction)
        func onComposerPreviewAttachment(_ attachment: ComposerAttachment)
        func onComposerRecallLastMessage()
    }
}

extension ComposerView.Delegate {
    func onComposerRecallLastMessage() {}
}

extension ComposerView: UIDropInteractionDelegate {
    @objc dynamic func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        ComposerDropPolicy.accepts(session.items.map(\.itemProvider), fromThisApp: session.localDragSession != nil, inputCovered: approvalSection.isPresentingRequest)
    }

    @objc dynamic func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
        guard !approvalSection.isPresentingRequest else {
            dropContainer.backgroundColor = .clear
            return .init(operation: .forbidden)
        }
        return .init(operation: .copy)
    }

    @objc dynamic func dropInteraction(_: UIDropInteraction, sessionDidEnter _: UIDropSession) {
        setDropHighlight(true)
    }

    @objc dynamic func dropInteraction(_: UIDropInteraction, sessionDidExit _: any UIDropSession) {
        setDropHighlight(false)
    }

    @objc dynamic func dropInteraction(_: UIDropInteraction, sessionDidEnd _: UIDropSession) {
        setDropHighlight(false)
    }

    @objc dynamic func dropInteraction(_: UIDropInteraction, performDrop session: any UIDropSession) {
        setDropHighlight(false)
        delegate?.onComposerImport(.drop(session.items.map(\.itemProvider)))
    }

    @objc private dynamic func setDropHighlight(_ active: Bool) {
        UIView.animate(withDuration: 0.25) { self.dropContainer.backgroundColor = active ? self.tintColor.withAlphaComponent(0.05) : .clear }
    }
}
