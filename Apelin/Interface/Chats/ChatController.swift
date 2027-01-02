import ApelinCore
import ApelinProtocol
import ListViewKit
import Litext
import os
import SnapKit
import SPIndicator
import UIKit

/// Single conversation detail page reused across chat switches (`use(_:)`).
final class ChatController: UIViewController, ComposerView.Delegate, UIScrollViewDelegate {
    private(set) var chat: ChatSummary?
    var runtime: ChatRuntime!
    @objc dynamic var onDelete: ((UUID) -> Void)?
    var onOpenGit: (() -> Void)?

    private let titleView = ChatTitleView()
    private var messageList = ListView<ChatMessage>()
    private let composer = ComposerView()
    private let composerBackground = UIView()
    private let topBlur = ChatTopBlurView()
    private let latestMessageButton = UIButton(type: .system)
    @objc private dynamic weak var tracePage: TraceController?
    /// The open thought's box the reader scrolled away from: it fills itself
    /// behind the reader's back, so the list stops following the turn until
    /// they ask to go back to the latest message.
    @objc private dynamic weak var pausedThought: ChatThoughtRow?
    /// Whether the latest-message button currently means the paused thought.
    @objc private dynamic var latestButtonTargetsThought = false
    private var quietWork: DispatchWorkItem?
    private var rateWork: DispatchWorkItem?

    private var messages: [ChatMessage] = []
    @objc private dynamic var turnMessage: UUID?
    @objc private dynamic var followedTurn: UUID?
    @objc private dynamic var firstRevealID: UUID?
    private var latestMessageMotion = TurnFollowing.Motion()
    @objc private dynamic var latestMessageDisplayLink: CADisplayLink?
    @objc private dynamic var isHoldingLatestMessage = false

    @MainActor
    private final class LatestMessageFrameTarget: NSObject {
        @objc dynamic weak var controller: ChatController?

        @objc dynamic func advance(_ link: CADisplayLink) {
            guard let controller else {
                link.invalidate()
                return
            }
            controller.advanceLatestMessage(link)
        }
    }
    private var shownApproval: ChatMessage?
    @objc private dynamic var checkingOwner: UUID?
    @objc private dynamic var stoppableChat: UUID?
    @objc private dynamic var awaitingHydration: UUID?
    private var autoCompacting: Set<UUID> = []
    private var autoCompactAttempt: [UUID: UUID] = [:]
    @objc private dynamic var isSwitchingChat = false
    @objc private dynamic var typesOnAppear = false
    private var unsent: [UUID: (messages: Int, attachmentsLeftOut: Int)] = [:]
    @objc private dynamic var needsInitialScroll = false
    @objc private dynamic var holdsLatestMessage = false {
        didSet {
            if !holdsLatestMessage {
                firstRevealID = nil
                stopLatestMessageMotion()
            }
        }
    }
    private var readingPlace: (row: ChatMessage.ID, fraction: CGFloat)?
    @objc private dynamic var lastLayoutWidth: CGFloat = 0
    /// A row being unfolded or folded: its anchor is held while the list lays
    /// out again, and the scroll events that layout emits are not the reader's.
    @objc private dynamic var isResizingProcess = false
    private var modelLoader: Task<Void, Never>?
    private weak var modelSheet: ComposerChoiceSheet?
    private var selectionCheck: Task<Void, Never>?
    @objc private dynamic var attachmentImport: ComposerAttachmentImport?
    private var rewriteTask: Task<Void, Never>?

    private func cancelRewrite() {
        rewriteTask?.cancel()
        rewriteTask = nil
        composer.rewriteButton.isRewriting = false
    }

    private func rewrite(_ draft: String) {
        cancelRewrite()
        let selection = ChatModelChoice(summary: chat)
        guard let provider = selection.provider else {
            presentNotice(title: "Unable to Rewrite", message: String(localized: "Choose a model before rewriting."))
            return
        }
        let request = AgentRewritePromptRequest(text: draft, provider: provider, model: selection.model)
        composer.rewriteButton.isRewriting = true
        rewriteTask = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.rewriteTask = nil
                    self?.composer.rewriteButton.isRewriting = false
                }
            }
            do {
                let answer = try await ApelinService.app.agentRewritePrompt(request)
                try Task.checkCancellation()
                self?.composer.applyRewrite(original: draft, rewritten: answer.text)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.presentNotice(title: "Unable to Rewrite", message: error.readableMessage)
            }
        }
    }

    @objc private dynamic var distanceFromLatestMessage: CGFloat {
        max(0, messageList.maximumContentOffset.y - messageList.contentOffset.y)
    }

    private var rowMetrics: (height: CGFloat, scale: CGFloat) {
        ((view.window?.bounds.height ?? view.bounds.height) * 0.3, (view.window ?? view).traitCollection.displayScale)
    }

    init() {
        super.init(nibName: nil, bundle: nil)
        titleView.isUserInteractionEnabled = false
        if #unavailable(iOS 26) {
            let clear = UINavigationBarAppearance()
            clear.configureWithTransparentBackground()
            clear.shadowColor = .clear
            navigationItem.standardAppearance = clear
            navigationItem.scrollEdgeAppearance = clear
            navigationItem.compactAppearance = clear
            navigationItem.compactScrollEdgeAppearance = clear
        }
        navigationItem.titleView = titleView
        navigationItem.largeTitleDisplayMode = .never
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: nil)
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self, weak more] completion in
            guard let self, let more, let chat else { completion([]); return }
            ChatActions.menu(
                for: chat, runtime: runtime, from: self, anchor: more,
                onOpenGit: { [weak self] in self?.onOpenGit?() },
                onPrepareDistribution: { [weak self] in self?.sendPrompt($0) },
                onDelete: { [weak self] in self?.onDelete?($0) },
                completion: { items in
                    let groups = UIKit.UIAction(title: String(localized: "Model Groups"), image: UIImage(systemName: "square.stack.3d.up")) { [weak self] _ in
                        guard let self, self.chat?.id == chat.id else { return }
                        self.presentModelGroups()
                    }
                    completion([
                        self.workflowMenu(chat.id, project: chat.projectName),
                        UIMenu(options: .displayInline, children: [groups]),
                    ] + items)
                },
            )
        }])
        more.accessibilityLabel = String(localized: "More")
        navigationItem.rightBarButtonItem = more
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init()")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .pageBackground
        replaceMessageList()
        [topBlur, composerBackground, composer, latestMessageButton].forEach(view.addSubview)

        composerBackground.backgroundColor = .clear

        composer.delegate = self
        composer.approvalSection.onDecision = { [weak self] request, decision, alwaysAllowScreen, answer, notes in
            guard let self, let chat else { return }
            Task { await self.decide(request, decision, in: chat.id, alwaysAllowScreen: alwaysAllowScreen, answer: answer, notes: notes) }
        }
        composer.reviewSection.onDraftChanged = { [weak self] draft in
            guard let self, let chat = self.chat, self.runtime.workflowStatus(chat.id)?.revision == draft.revision else { return }
            self.runtime.saveReviewDraft(draft, for: chat.id)
        }
        composer.reviewSection.onRepair = { [weak self] draft in
            guard let self, let chat = self.chat, let status = self.runtime.workflowStatus(chat.id),
                  status.phase == "decision", status.revision == draft.revision,
                  !chat.isWorking else { return }
            let text = draft.repairText(for: status.issues)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let models = [status.choices.design, status.choices.implementation, status.choices.review]
            var request = WorkflowRequest(action: .repair, design: models[0], implementation: models[1], review: models[2])
            request.revision = draft.revision
            self.submitMessage(ComposerDraft(text: text), workflow: request) {}
        }
        composer.reviewSection.onAccept = { [weak self] in
            guard let self, let chat = self.chat, let status = self.runtime.workflowStatus(chat.id),
                  status.phase == "decision", !chat.isWorking else { return }
            let models = [status.choices.design, status.choices.implementation, status.choices.review]
            var request = WorkflowRequest(action: .accept, design: models[0], implementation: models[1], review: models[2])
            request.revision = status.revision
            self.submitMessage(ComposerDraft(text: String(localized: "Accept and Finish")), workflow: request) {}
        }
        composer.modelBar.onModeChanged = { [weak self] mode in
            ComposerModeStore.set(mode, for: self?.chat?.id)
        }
        composer.rewriteButton.onRewrite = { [weak self] in self?.rewrite($0) }
        composer.rewriteButton.onCancel = { [weak self] in self?.cancelRewrite() }
        composer.modelBar.onModelTapped = { [weak self] in self?.presentModelPicker() }
        composer.modelBar.onEffortTapped = { [weak self] in self?.presentEffortPicker() }
        composer.onCompactContext = { [weak self] in
            guard let self, let chat else { return }
            ChatActions.askToCompact(for: chat.id, runtime: self.runtime, from: self)
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshWorkflowMode), name: WorkflowSettings.didChange, object: nil)
        center.addObserver(self, selector: #selector(updateModelSelection), name: .composerModelSelectionChanged, object: nil)
        center.addObserver(self, selector: #selector(updateModelSelection), name: .apelinAccountNamesChanged, object: nil)
        center.addObserver(self, selector: #selector(enabledModelsChanged), name: .enabledModelsChanged, object: nil)
        center.addObserver(self, selector: #selector(ensureModelSelection), name: ModelLimitsStore.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        updateModelSelection()

        let safe = view.safeAreaLayoutGuide
        composer.snp.makeConstraints { make in
            if #available(iOS 17.0, *) {
                view.keyboardLayoutGuide.usesBottomSafeArea = false
                make.bottom.lessThanOrEqualTo(view.keyboardLayoutGuide.snp.top).offset(-composer.spacing)
                make.bottom.lessThanOrEqualTo(safe)
                make.bottom.equalTo(safe).priority(.high)
            } else {
                make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
            }
            make.centerX.equalTo(safe)
            make.width.lessThanOrEqualTo(750)
            make.leading.greaterThanOrEqualTo(safe).offset(16)
            make.trailing.lessThanOrEqualTo(safe).offset(-16)
            make.width.equalTo(safe).offset(-32).priority(.low)
        }
        composerBackground.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.bottom.equalToSuperview().offset(128) // covers keyboard bounce
            make.top.equalTo(composer.snp.top).offset(-4)
        }

        var config: UIButton.Configuration = .plain()
        if #available(iOS 26, *) {
            config = .glass()
        } else {
            config.background.customView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        }
        config.image = UIImage(systemName: "chevron.down")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        latestMessageButton.configuration = config
        latestMessageButton.accessibilityLabel = String(localized: "Scroll to latest message")
        latestMessageButton.isHidden = true
        latestMessageButton.alpha = 0
        latestMessageButton.addAction(UIKit.UIAction { [weak self] _ in self?.revealLatestFromButton() }, for: .touchUpInside)
        let collapsePress = UILongPressGestureRecognizer(target: self, action: #selector(collapseLatestMessagePressed(_:)))
        collapsePress.cancelsTouchesInView = true
        latestMessageButton.addGestureRecognizer(collapsePress)
        latestMessageButton.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Collapse all and scroll to latest message")) { [weak self] _ in
                guard let self, self.chat != nil else { return false }
                self.collapseAndRevealLatestMessage()
                return true
            },
        ]
        latestMessageButton.snp.makeConstraints { make in
            make.centerX.equalTo(safe)
            make.bottom.equalTo(composerBackground.snp.top).offset(-8)
            make.size.equalTo(44)
        }
    }

    @objc private dynamic func replaceMessageList() {
        firstRevealID = nil
        let (contentInset, indicatorInset) = (messageList.contentInset, messageList.verticalScrollIndicatorInsets)
        pausedThought = nil
        messageList.delegate = nil
        messageList.layer.mask = nil
        messageList.removeFromSuperview()
        messageList = ListView<ChatMessage>()
        let insets = view.safeAreaInsets
        messageList.frame = view.bounds.inset(by: UIEdgeInsets(top: 0, left: insets.left, bottom: 0, right: insets.right))
        messageList.contentInset = contentInset
        messageList.verticalScrollIndicatorInsets = indicatorInset
        messageList.backgroundColor = .clear
        messageList.keyboardDismissMode = .interactive
        messageList.delegate = self
        messageList.rows {
            ListRow(ChatTurnHeaderRow.self).when(\.isTurnHeader).height {
                ChatTurnHeaderRow.height(for: $0, width: $1.width)
            }.configure { [weak self] row, message, _ in
                row.show(message)
                row.onToggle = { [weak self] in
                    guard let self else { return }
                    resizeProcess(anchoredAt: message.id) {
                        self.showTranscript(self.messages, animated: false)
                    }
                }
            }
            ListRow(ChatActivityRow.self).when { !$0.isTurnHeader && $0.role.isActivity }.height { ChatActivityRow.height(for: $0, width: $1.width) }.configure { [weak self] row, message, _ in
                row.onThoughtScrollChange = { [weak self] thought in self?.thoughtScrollFollowingChanged(thought) }
                row.show(message)
                // The steps were folded or unfolded: the row is measured
                // again, and what is under it moves, without the list being
                // rebuilt.
                row.onToggle = { [weak self] in
                    guard let self else { return }
                    refreshExpandedProcess()
                    resizeProcess(anchoredAt: message.id) {
                        self.messageList.invalidateLayout(forRowWith: message.id)
                    }
                }
                row.onOpenPage = { [weak self] in
                    guard let self else { return }
                    let page = TraceController(message: message)
                    tracePage = page
                    presentPageAsFormSheet(page)
                }
            }
            ListRow(ChatCompactionRow.self).when { $0.role == .compaction }.height { ChatCompactionRow.height(for: $0, width: $1.width) }.configure { [weak self] row, message, _ in
                row.show(message)
                row.onOpen = { [weak self] in self?.presentPageAsFormSheet(ChatCompactionController(summary: message.text)) }
            }
            ListRow(ChatFailureRow.self).when { $0.failure != nil }.heightDependsOnIndex().height { [weak self] message, context in
                let canRetry = self?.retryableUserMessage(before: message.id) != nil
                return ChatFailureRow.height(for: message, width: context.width, showsRetry: canRetry)
            }.configure { [weak self] row, message, _ in
                row.show(message)
                let wasShowing = row.onRetry != nil
                let canRetry = self?.retryableUserMessage(before: message.id) != nil
                row.onRetry = canRetry ? { [weak self] in self?.retryFailedTurn(at: message.id) } : nil
                if wasShowing != canRetry {
                    self?.messageList.invalidateLayout(forRowWith: message.id)
                }
            }
            ListRow(ChatMessageRow.self).height { [weak self] message, context in
                let (heightLimit, scale) = self?.rowMetrics ?? (0, 0)
                return ChatMessageRow.height(for: message, width: context.width, maximumAttachmentHeight: heightLimit, displayScale: scale)
            }.configure { [weak self] row, message, _ in
                let chatID = self?.chat?.id
                (row.attachmentHeightLimit, row.displayScale) = self?.rowMetrics ?? (0, 0)
                let isStreaming = !message.hasReplyFooter && self?.chat?.isWorking == true
                    && message.id == self?.messages.last(where: { $0.role == .assistant })?.id
                let revealFirst = self?.firstRevealID == message.id
                if revealFirst { self?.firstRevealID = nil }
                row.show(message, isStreaming: isStreaming, revealFirst: revealFirst)
                row.onAttachmentLayoutChanged = { [weak self] in
                    guard let self, chat?.id == chatID else { return }
                    messageList.reconfigureRow(with: message.id)
                    messageList.invalidateLayout(forRowWith: message.id)
                }
                row.onPreview = { [weak self] in self?.onComposerPreviewAttachment($0) }
                row.onPreviewImages = { [weak self] in self?.previewAttachments($0, selectedID: $1) }
                let actionID = message.replyActionID ?? message.id
                let rowID = message.id
                row.contextMenuProvider = { [weak self, weak row] point in
                    guard let self, let row, let chatID, chat?.id == chatID,
                          !selectionHandlesMenu(at: messageList.convert(point, from: row)) else { return nil }
                    return messageContextMenu(for: rowID, in: chatID, row: row)
                }
                row.onMore = { [weak self, weak row] in
                    guard let self, row?.window != nil, chat?.id == chatID else { return }
                    presentMessageMenu(for: actionID, rowID: rowID, row: row)
                }
                row.onCopy = { [weak self, weak row] in
                    guard let self, chat?.id == chatID,
                          let target = messages.first(where: { $0.id == actionID }) else { return }
                    copyMessage(target, rowID: rowID, row: row)
                }
                row.onRewind = { [weak self, id = message.id] in
                    guard let self, chat?.id == chatID else { return }
                    presentRewind(for: id)
                }
            }
        }
        view.insertSubview(messageList, at: 0)
        setContentScrollView(messageList, for: .top)
        if #available(iOS 26, *) {
            messageList.topEdgeEffect.isHidden = true
        }
        messageList.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sayUnsent()
        guard typesOnAppear else { return }
        typesOnAppear = false
        composer.beginEditing()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right
        guard width != lastLayoutWidth else { return }
        if lastLayoutWidth > 0, !needsInitialScroll {
            if distanceFromLatestMessage <= 2 {
                holdsLatestMessage = true
            } else if !holdsLatestMessage, readingPlace == nil {
                let line = messageList.contentOffset.y + messageList.adjustedContentInset.top
                readingPlace = messageList.indicesForVisibleRows.sorted().lazy.compactMap { [messageList] index -> (ChatMessage.ID, CGFloat)? in
                    let frame = messageList.rectForRow(at: index)
                    guard frame.height > 0, frame.maxY > line else { return nil }
                    return (messageList.content[index].id, min(max((line - frame.minY) / frame.height, 0), 1))
                }.first
            }
        }
        lastLayoutWidth = width
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bottom = max(max(view.bounds.height - composerBackground.frame.minY, 0) - view.safeAreaInsets.bottom, 0)
        if messageList.contentInset.bottom != bottom + 16 {
            let keepsLatest = !isReadingPanel && visiblePausedThought == nil
                && (holdsLatestMessage || distanceFromLatestMessage <= 2)
            messageList.contentInset.bottom = bottom + 16
            if keepsLatest {
                scrollToLatest()
            }
        }
        if messageList.verticalScrollIndicatorInsets.bottom != bottom {
            messageList.verticalScrollIndicatorInsets.bottom = bottom
        }
        // Wait until `use(_:)` finishes swapping rows before settling initial bottom scroll.
        if needsInitialScroll, !isSwitchingChat, view.window != nil, messageList.bounds.width > 0, messageList.bounds.height > 0 {
            needsInitialScroll = false
            for _ in 0 ... messageList.content.count {
                let prev = (messageList.contentOffset.y, messageList.maximumContentOffset.y)
                messageList.scrollToBottom(animated: false)
                messageList.layoutIfNeeded()
                let curr = (messageList.contentOffset.y, messageList.maximumContentOffset.y)
                if abs(curr.0 - curr.1) <= 0.5 || (abs(curr.0 - prev.0) <= 0.5 && abs(curr.1 - prev.1) <= 0.5) {
                    break
                }
            }
            needsInitialScroll = abs(messageList.contentOffset.y - messageList.maximumContentOffset.y) > 0.5
        }
        if holdsLatestMessage, !isReadingPanel, visiblePausedThought == nil {
            messageList.layoutIfNeeded()
            if distanceFromLatestMessage > 0.5 {
                scrollToLatest()
            }
        } else if let place = readingPlace {
            readingPlace = nil
            if !messageList.isTracking, !messageList.isDecelerating {
                messageList.layoutIfNeeded()
                let frame = messageList.rectForRow(with: place.row)
                let target = min(max(frame.minY + place.fraction * frame.height - messageList.adjustedContentInset.top, messageList.minimumContentOffset.y), messageList.maximumContentOffset.y)
                if frame.height > 0, abs(target - messageList.contentOffset.y) > 0.5 {
                    messageList.contentOffset = CGPoint(x: messageList.contentOffset.x, y: target)
                }
            }
        }
        updateLatestMessageButton()
        topBlur.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: min(view.bounds.height, view.safeAreaInsets.top))
    }

    func use(_ chat: ChatSummary) {
        loadViewIfNeeded()
        let previous = self.chat
        self.chat = chat
        ConversationNotices.shared.withdraw(session: runtime.records[chat.id]?.sessionID)
        updateModelSelection()
        ensureModelSelection()
        composer.setRunMode(ComposerModeStore.mode(for: chat.id))
        composer.modelBar.workflowButton.preferredMenuElementOrder = .fixed
        composer.modelBar.workflowButton.menu = UIMenu(children: [workflowOptions(chat.id, project: chat.projectName, quick: true)])
        refreshWorkflowMode()
        refreshTodo(for: chat.id)
        title = chat.displayTitle
        titleView.setTitle(chat.displayTitle, animated: previous != nil && view.window != nil)
        guard previous?.id != chat.id else { return }
        cancelRewrite()
        stopLatestMessageMotion()
        // Stay pinned while rows and the composer settle, until the reader drags.
        (isSwitchingChat, needsInitialScroll, holdsLatestMessage, readingPlace) = (true, true, true, nil)
        pausedThought = nil
        // What a thought the other conversation was writing had drawn is
        // nothing to this one.
        ChatStreamPacing.forget()
        defer { isSwitchingChat = false }
        replaceMessageList()
        if let previous, awaitingHydration != previous.id {
            runtime.saveDraft(composer.draft, for: previous.id)
        }
        let deferred = runtime.isDeferred(chat.id)
        awaitingHydration = deferred ? chat.id : nil
        composer.restore(draft: runtime.records[chat.id]?.draft ?? ComposerDraft())
        if deferred {
            let loadingID = chat.id
            Task { [weak self] in
                let loaded = await self?.runtime.ensureLoaded(loadingID) ?? false
                guard let self, loaded, self.chat?.id == loadingID else { return }
                restoreLoadedDraftIfNeeded(for: loadingID)
                needsInitialScroll = true
                refreshRuntime()
                messageList.scrollToBottom(animated: false)
                updateLatestMessageButton()
                view.setNeedsLayout()
            }
        }
        let transcript = runtime.transcript(chat.id)
        composer.queuePanel.presenter = { [weak self] in self }
        messages = transcript.turnRows
        turnMessage = TurnFollowing.turnMessage(in: messages)
        followedTurn = runtime.records[chat.id]?.summary.isWorking == true ? turnMessage : nil
        showTranscript(messages)
        refreshRuntime()
        messageList.scrollToBottom(animated: false)
        updateLatestMessageButton()
        view.setNeedsLayout()
        sayUnsent()
    }

    @objc private dynamic func appDidBecomeActive() {
        if let chat, view.window != nil {
            ConversationNotices.shared.withdraw(session: runtime.records[chat.id]?.sessionID)
        }
        sayUnsent()
    }

    @objc dynamic func refreshRuntime() {
        guard let chat, let summary = runtime.records[chat.id]?.summary else { return }
        self.chat = summary
        if chat.modelProvider != summary.modelProvider || chat.modelName != summary.modelName || chat.modelGroupID != summary.modelGroupID {
            updateModelSelection()
        }
        composer.setRunMode(ComposerModeStore.mode(for: chat.id))
        refreshWorkflowMode()
        if title != summary.displayTitle {
            title = summary.displayTitle
        }
        titleView.setTitle(summary.displayTitle, animated: view.window != nil)
        let transcript = runtime.transcript(chat.id)
        // A new chat may not have a session until its first send. Bind each snapshot
        // to its own session so even a delayed sheet dismissal cannot target another.
        let sessionID = runtime.records[chat.id]?.sessionID
        composer.queuePanel.onAction = { [weak self, runtime = self.runtime, id = chat.id, sessionID] action, messageID, text, order in
            guard let sessionID, let runtime, runtime.records[id]?.sessionID == sessionID else { throw CancellationError() }
            // Even after navigation, Cancel must release the original session's hold.
            if action != .resume || messageID == nil {
                guard self?.chat?.id == id else { throw CancellationError() }
            }
            if action == .resume, messageID == nil, let self, self.workflowActive(id) {
                self.confirmQueueRetry(id)
                return
            }
            try await runtime.manageQueue(in: id, sessionID: sessionID, action: action, messageID: messageID, text: text, order: order)
        }
        composer.queuePanel.show(transcript.pendingQueue, chat: chat.id,
                                 running: transcript.isWorking && !transcript.pendingQueue.paused)
        composer.setContext(
            transcript.contextUsage,
            compactable: runtime.canCompact(chat.id),
            compacting: transcript.isCompacting,
        )
        refreshTodo(for: chat.id)
        // Streaming usually changes the last row; compare it before the entire history.
        let items = transcript.turnRows
        if messages.count != items.count || !messages.reversed().elementsEqual(items.reversed()) {
            let readsPanel = isReadingPanel || visiblePausedThought != nil
            if readsPanel {
                if followedTurn != nil || holdsLatestMessage {
                    messageList.cancelCurrentScrolling()
                }
                followedTurn = nil
                holdsLatestMessage = false
            }
            let revealsCompaction = !readsPanel && followedTurn == nil && distanceFromLatestMessage <= 2
                && items.last?.role == .compaction && items.last?.id != messages.last?.id
            // Measure before applying rows: a new line moves the bottom away from the reader.
            let heldLatest = !readsPanel && (holdsLatestMessage || distanceFromLatestMessage <= 2)
            // Only animate a new live row, never a restored or recycled reply.
            if heldLatest, summary.isWorking || chat.isWorking, !isSwitchingChat, !needsInitialScroll,
               awaitingHydration == nil, messageList.window != nil, canScrollToLatest,
               let reply = items.last(where: { $0.role == .assistant }),
               reply.id != messages.last(where: { $0.role == .assistant })?.id,
               !messages.contains(where: { $0.id == reply.id }) {
                firstRevealID = reply.id
            }
            messages = items
            let message = TurnFollowing.turnMessage(in: items)
            if message != turnMessage {
                (turnMessage, followedTurn) = (message, readsPanel ? nil : message)
            }
            showTranscript(items)
            if followedTurn != nil, heldLatest, canScrollToLatest {
                holdsLatestMessage = true
                readingPlace = nil
                scrollToLatest()
            }
            if revealsCompaction {
                revealLatestMessage()
            }
            updateLatestMessageButton()
        }
        quietWork?.cancel()
        quietWork = transcript.quietDeadline.map { deadline in
            let item = DispatchWorkItem { [weak self] in
                self?.quietWork = nil
                self?.refreshRuntime()
            }
            // Margin past deadline so rebuilt rows cross `quietDeadline`.
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow) + 0.05, execute: item)
            return item
        }
        rateWork?.cancel()
        let isRunning = summary.isWorking || transcript.isWorking
        if isRunning {
            // The rate is a live status indicator, not a transient sample. Keep
            // it visible for the whole run and use zero while no fresh samples
            // are available, so expiry cannot make the bottom bar flicker.
            let rate = transcript.outputRate(at: Date())
            composer.modelBar.setOutputRate(rate?.tokensPerSecond ?? 0)
            if let rate {
                let item = DispatchWorkItem { [weak self] in
                    self?.rateWork = nil
                    // Re-evaluate the sample at expiry. The label remains
                    // visible and becomes 0 until the next host sample arrives.
                    self?.refreshRuntime()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, rate.expires.timeIntervalSinceNow) + 0.05, execute: item)
                rateWork = item
            } else {
                rateWork = nil
            }
        } else {
            // Only a completed task hides the indicator.
            rateWork = nil
            composer.modelBar.setOutputRate(nil)
        }
        syncApproval(in: messages)
        syncReview()
        compactIfFull(
            chat.id,
            usage: transcript.contextUsage,
            isWorking: summary.isWorking,
            isCompacting: transcript.isCompacting,
            turn: transcript.messages.last { $0.role == .user && !$0.isQueued }?.id,
        )
        let stoppable = summary.isWorking ? chat.id : nil
        if stoppable != stoppableChat {
            stoppableChat = stoppable
            for index in messageList.indicesForVisibleRows where messageList.content.indices.contains(index) {
                messageList.reconfigureRow(with: messageList.content[index].id)
            }
            composer.modelBar.setOutputCancellation(summary.isWorking ? { [weak self] in
                guard let self else { return }
                Task {
                    do { try await self.runtime.stop(chat.id) }
                    catch { self.presentNotice(title: "Unable to Stop", message: error.readableMessage) }
                }
            } : nil)
        }
    }

    /// At the reader's threshold, try between turns as soon as there is
    /// history to compact. The worker also checks before model requests; at
    /// 0% asking after each completed turn is the whole of the trigger.
    private func compactIfFull(
        _ id: UUID,
        usage: ChatContextUsage?,
        isWorking: Bool,
        isCompacting: Bool,
        turn: UUID?,
    ) {
        guard Preferences.automaticCompression, !isWorking, !isCompacting,
              let usage, usage.window > 0, usage.tokens > 0,
              usage.fraction >= Preferences.compressionThreshold,
              let turn, !autoCompacting.contains(id),
              autoCompactAttempt[id] != turn,
              runtime.canCompact(id)
        else { return }
        autoCompactAttempt[id] = turn
        autoCompacting.insert(id)
        Task { @MainActor in
            _ = try? await runtime.compact(id)
            autoCompacting.remove(id)
            refreshRuntime()
        }
    }

    private func decide(_ request: ChatMessage, _ decision: ApprovalDecision, in chatID: UUID, alwaysAllowScreen: Bool = false, answer: AgentQuestionAnswer? = nil, notes: String? = nil) async {
        if let status = runtime.workflowStatus(chatID), status.phase == "approval", status.revision == request.id {
            guard chat?.id == chatID, shownApproval == request, runtime.records[chatID]?.summary.isWorking == false else { return }
            shownApproval = nil
            composer.showApproval(nil)
            guard decision == .approve else {
                UserDefaults.standard.set(status.revision.uuidString, forKey: "workflow.dismissed." + chatID.uuidString)
                return
            }
            let models = status.choices
            var action = WorkflowRequest(action: .approve, design: models.design, implementation: models.implementation, review: models.review)
            action.revision = status.revision
            let note = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            action.approvalNotes = note?.isEmpty == false ? note : nil
            submitMessage(ComposerDraft(text: String(localized: "Approve") + " " + ComposerMode.plan.pillTitle), workflow: action) {}
            return
        }
        var ownerVerified: Bool?
        if decision == .approve, request.runsAsRoot {
            guard checkingOwner == nil else { return }
            checkingOwner = request.id
            let confirmed = await DeviceOwnerCheck.confirm(reason: String(localized: "Approve a command that runs as root on this device."))
            checkingOwner = nil
            guard confirmed else {
                presentErrorIndicator(title: String(localized: "Not Approved"), message: String(localized: "The request is still waiting."), haptic: .error, announce: false)
                return
            }
            ownerVerified = true
        }
        let allowScreen = alwaysAllowScreen && request.isScreenControl && !request.runsAsRoot && AgentPermissions.mode != .confirm
        do { try await runtime.approve(request.id, in: chatID, decision: decision, ownerVerified: ownerVerified, alwaysAllowScreen: allowScreen, answer: answer) }
        catch { presentNotice(title: "Unable to Send Decision", message: error.readableMessage) }
    }

    private func syncApproval(in items: [ChatMessage]) {
        var request = chat.flatMap { runtime.runsTurn($0.id) ? items.first { $0.role.needsApproval } : nil }
        if let id = chat?.id, runtime.records[id]?.summary.isWorking == false,
           let status = runtime.workflowStatus(id), status.phase == "approval",
           UserDefaults.standard.string(forKey: "workflow.dismissed." + id.uuidString) != status.revision.uuidString {
            let models = status.choices
            let detail = [String(localized: "Approve") + " " + ComposerMode.plan.pillTitle,
                          ComposerMode.build.pillTitle + ": " + models.implementation.provider.displayName + " / " + models.implementation.model,
                          String(localized: "Review") + ": " + models.review.provider.displayName + " / " + models.review.model,
                          String(localized: "Providers may receive chat, attachments, project context and long-term memory. Automatic batches may incur extra charges.")].joined(separator: "\n")
            var approval = ChatMessage(id: status.revision, role: .approval(nil), text: String(format: String(localized: "Switch to %@?"), ComposerMode.build.pillTitle) + "\n\n" + detail)
            approval.allowsApprovalNotes = true
            request = approval
        }
        guard request != shownApproval else { return }
        shownApproval = request
        composer.showApproval(request)
    }

    @objc private dynamic func revealLatestMessage() {
        messageList.scrollToBottom(animated: !UIAccessibility.isReduceMotionEnabled)
        updateLatestMessageButton()
    }

    @objc dynamic private func collapseLatestMessagePressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        collapseAndRevealLatestMessage()
    }

    @objc dynamic private func collapseAndRevealLatestMessage() {
        guard chat != nil else { return }
        var ids = Set<UUID>()
        func collect(_ rows: [ChatMessage]) {
            for row in rows {
                ids.insert(row.id)
                collect(row.trace)
            }
        }
        collect(messages)
        ChatTraceExpansion.collapse(ids: ids)
        readingPlace = nil
        holdsLatestMessage = false
        needsInitialScroll = true
        // Expansion isn't part of row equality. Drop cached heights offscreen too.
        replaceMessageList()
        showTranscript(messages, animated: false)
        messageList.scrollToBottom(animated: false)
        view.setNeedsLayout()
        updateLatestMessageButton()
    }

    @objc dynamic private func refreshExpandedProcess() {
        func isOpen(_ row: ChatMessage) -> Bool {
            if let turn = row.turnMessageID {
                return ChatTraceExpansion.isExpanded(turn: turn)
            }
            return ChatTraceExpansion.isExpanded(thought: row.id)
                || ChatTraceExpansion.isExpanded(call: row.id)
                || row.trace.contains(where: isOpen)
        }
        composer.setExpandedProcess(messages.contains(where: isOpen))
    }

    private func showTranscript(_ items: [ChatMessage], animated: Bool = true) {
        refreshExpandedProcess()
        let visible = ChatProcessPresentation.rows(items) { ChatTraceExpansion.isExpanded(turn: $0) }
        if let page = tracePage, let message = visible.first(where: { $0.id == page.messageID }) {
            page.show(message)
        }
        messageList.apply(visible, animated: animated && !isSwitchingChat && !UIAccessibility.isReduceMotionEnabled)
        syncApproval(in: items)
        syncReview()
    }

    private func syncReview() {
        guard let chat else {
            composer.showReview(nil, draft: nil)
            return
        }
        let status = runtime.workflowStatus(chat.id)
        let draft = status?.reviewDraft(restoring: runtime.records[chat.id]?.reviewDraft)
        if let draft { runtime.saveReviewDraft(draft, for: chat.id) }
        composer.showReview(status, draft: draft)
    }

    @objc private dynamic func updateModelSelection() {
        let choice = ChatModelChoice(summary: chat)
        let selection = choice.single
        composer.modelBar.setModel(
            selection?.provider,
            accountName: selection.flatMap { AccountNames.customName(for: $0.provider) },
            model: selection?.model,
            groupName: choice.group?.name,
        )
        composer.modelBar.setEfforts(selection?.supportedEfforts ?? [], selected: selection?.effort)
        if let modelSheet, presentedViewController === modelSheet {
            updateSpeedMenu(modelSheet)
        }
    }

    @objc private dynamic var canScrollToLatest: Bool {
        !isHoldingLatestMessage && !isResizingProcess && !messageList.isTracking
            && !messageList.isDragging && !messageList.isDecelerating
            && !isReadingPanel && visiblePausedThought == nil
    }

    @objc private dynamic func stopLatestMessageMotion() {
        latestMessageDisplayLink?.invalidate()
        latestMessageDisplayLink = nil
        latestMessageMotion = TurnFollowing.Motion()
    }

    @objc private dynamic func advanceLatestMessage(_ link: CADisplayLink) {
        guard latestMessageDisplayLink === link else {
            link.invalidate()
            return
        }
        guard holdsLatestMessage, canScrollToLatest, messageList.window != nil,
              distanceFromLatestMessage > 0.5 else {
            stopLatestMessageMotion()
            return
        }
        let offset = messageList.contentOffset
        let remaining = distanceFromLatestMessage
        let step = UIAccessibility.isReduceMotionEnabled ? remaining
            : latestMessageMotion.step(remaining: remaining, frame: link.targetTimestamp - link.timestamp)
        isHoldingLatestMessage = true
        messageList.setContentOffset(CGPoint(x: offset.x, y: offset.y + step), animated: false)
        isHoldingLatestMessage = false
        if distanceFromLatestMessage <= 0.5 || abs(messageList.contentOffset.y - offset.y) < 0.01 {
            stopLatestMessageMotion()
        }
    }

    @objc private dynamic func scrollToLatest() {
        guard canScrollToLatest, distanceFromLatestMessage > 0.5 else { return }
        if holdsLatestMessage, UIView.inheritedAnimationDuration == 0, !UIAccessibility.isReduceMotionEnabled,
           !needsInitialScroll, !isSwitchingChat, messageList.window != nil,
           latestMessageDisplayLink != nil || (followedTurn != nil && chat?.isWorking == true) {
            guard latestMessageDisplayLink == nil else { return }
            let target = LatestMessageFrameTarget()
            target.controller = self
            let link = CADisplayLink(target: target, selector: #selector(LatestMessageFrameTarget.advance(_:)))
            latestMessageDisplayLink = link
            link.add(to: .main, forMode: .common)
            return
        }
        stopLatestMessageMotion()
        isHoldingLatestMessage = true
        defer { isHoldingLatestMessage = false }
        // Direct `contentOffset` rides inherited composer/sidebar animations; `scrollToBottom` skips them.
        if UIView.inheritedAnimationDuration > 0 {
            messageList.contentOffset = messageList.maximumContentOffset
        } else {
            messageList.scrollToBottom(animated: false)
        }
    }

    private func selectionHandlesMenu(at point: CGPoint) -> Bool {
        var pending = messageList.subviews
        while let view = pending.popLast() {
            pending.append(contentsOf: view.subviews)
            guard let label = view as? TextLabelView, label.selectionRange != nil else { continue }
            if label.selectionContains(point, from: messageList) { return true }
            label.clearSelection()
        }
        return false
    }

    private func messageContextMenu(for id: UUID, in chatID: UUID, row: ChatMessageRow) -> UIMenu? {
        // Resolve the pressed segment again on invocation: it can stream, disappear or be reused.
        let current = { [weak self] () -> ChatMessage? in
            guard let self, chat?.id == chatID, let message = messages.first(where: { $0.id == id }),
                  !message.isQueued, message.role == .user || message.role == .assistant,
                  !message.text.isEmpty || !message.attachments.isEmpty else { return nil }
            return message
        }
        guard let message = current() else { return nil }
        var groups: [UIMenu] = []
        if message.role == .user, chat?.isWorking == false {
            groups.append(UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Edit and Resend"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    guard let self, chat?.isWorking == false, let latest = current(), latest.role == .user else { return }
                    editAndResend(latest)
                },
            ]))
        }
        if !message.text.isEmpty {
            groups.append(UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    guard let latest = current() else { return }
                    self?.copyText(latest.text)
                },
                UIAction(title: String(localized: "View Raw"), image: UIImage(systemName: "eye")) { [weak self] _ in
                    guard let latest = current() else { return }
                    self?.presentRawMessage(latest.text)
                },
            ]))
        }
        var share: [UIMenuElement] = [
            UIAction(title: String(localized: "Copy as Image"), image: UIImage(systemName: "text.below.photo")) { [weak row] _ in
                guard current() != nil, let image = row?.messageImage(for: id) else { return }
                UIPasteboard.general.image = image
                SPIndicator.present(title: String(localized: "Copied"), preset: .done, haptic: .success)
            },
        ]
        if !message.text.isEmpty {
            share.append(UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak row] _ in
                guard let self, let latest = current(), !latest.text.isEmpty, presentedViewController == nil else { return }
                let sheet = UIActivityViewController(activityItems: [latest.text], applicationActivities: nil)
                if let popover = sheet.popoverPresentationController {
                    popover.sourceView = view
                    popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                    if let row, row.isShowing(id) {
                        let visible = row.convert(row.bounds, to: view).intersection(view.bounds)
                        if !visible.isEmpty { popover.sourceRect = visible }
                    }
                }
                present(sheet, animated: true)
            })
        }
        groups.append(UIMenu(options: .displayInline, children: share))
        return UIMenu(children: groups)
    }

    private func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        SPIndicator.present(title: String(localized: "Copied"), preset: .done, haptic: .success)
    }

    private func presentRawMessage(_ text: String) {
        guard presentedViewController == nil, !text.isEmpty else { return }
        let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.label])
        let page = MonospacedTextViewController(title: String(localized: "Raw Content"), attributedText: attributed)
        page.navigationItem.rightBarButtonItem = .icon(systemName: "doc.on.doc", label: String(localized: "Copy")) { [weak self] in
            self?.copyText(text)
        }
        presentPageAsFormSheet(page)
    }

    private func messagePreview(_ message: ChatMessage) -> String {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? String(localized: "Attachment") : String(text.prefix(300))
    }

    private func presentRewind(for id: UUID) {
        guard presentedViewController == nil, let chat,
              let message = messages.first(where: { $0.id == id }), message.role == .user else { return }
        let noCode = String(localized: "No code was saved before this message.")
        var actions: [MessageActionSheet.Action] = [
            .init(title: String(localized: "Restore Code and Conversation"), subtitle: noCode,
                  symbol: "arrow.counterclockwise"),
            .init(title: String(localized: "Restore Conversation Only"),
                  subtitle: String(localized: "Keeps the code as it is and takes the chat back to before this message."),
                  symbol: "text.bubble"),
            .init(title: String(localized: "Restore Code Only"), subtitle: noCode,
                  symbol: "chevron.left.forwardslash.chevron.right"),
        ]
        if !chat.isWorking { actions.append(resendAction(message, chatID: chat.id)) }
        let sheet = MessageActionSheet(title: String(localized: "Checkpoint & Rewind"),
                                       preview: messagePreview(message), actions: actions)
        MessageActionSheet.present(sheet, from: self)
    }

    private func resendAction(_ message: ChatMessage, chatID: UUID) -> MessageActionSheet.Action {
        .init(title: String(localized: "Edit and Resend"), symbol: "pencil") { [weak self] in
            guard let self, self.chat?.id == chatID, self.chat?.isWorking == false else { return }
            editAndResend(message)
        }
    }

    private func presentMessageMenu(for id: UUID, rowID: UUID, row: ChatMessageRow?) {
        guard presentedViewController == nil, let chat,
              let message = messages.first(where: { $0.id == id }), !message.text.isEmpty else { return }
        let chatID = chat.id
        var actions: [MessageActionSheet.Action] = []
        if !chat.isWorking {
            if message.role == .user {
                actions.append(resendAction(message, chatID: chatID))
            } else {
                actions.append(.init(title: String(localized: "Edit Message"), symbol: "pencil"))
            }
        }
        actions.append(.init(title: String(localized: "Copy Text"), symbol: "doc.on.doc") { [weak self, weak row] in
            guard let self, self.chat?.id == chatID else { return }
            copyMessage(message, rowID: rowID, row: row)
        })
        actions.append(.init(title: String(localized: "Fork from Here"), symbol: "arrow.triangle.branch"))
        if !chat.isWorking {
            actions.append(.init(title: String(localized: "Delete Message"), symbol: "trash", destructive: true))
        }
        let sheet = MessageActionSheet(title: String(localized: "More"), preview: messagePreview(message), actions: actions)
        MessageActionSheet.present(sheet, from: self)
    }

    private func copyMessage(_ message: ChatMessage, rowID: UUID, row: ChatMessageRow?) {
        guard !message.text.isEmpty else { return }
        UIPasteboard.general.string = message.text
        row?.showCopied(for: rowID)
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Copied"))
    }

    private func editAndResend(_ message: ChatMessage) {
        guard let chat else { return }
        let draft = ComposerDraft(text: message.text, attachments: message.attachments)
        composer.restore(draft: draft)
        runtime.saveDraft(draft, for: chat.id)
        composer.beginEditing()
    }

    private func retryableUserMessage(before failureID: UUID) -> ChatMessage? {
        guard let index = messages.firstIndex(where: { $0.id == failureID }) else { return nil }
        return messages[..<index].last { $0.role == .user && (!$0.text.isEmpty || !$0.attachments.isEmpty) }
    }

    private func retryFailedTurn(at failureID: UUID) {
        guard let userMessage = retryableUserMessage(before: failureID) else { return }
        if chat?.isWorking == true {
            editAndResend(userMessage)
            return
        }
        onComposerSubmit(draft: ComposerDraft(text: userMessage.text, attachments: userMessage.attachments)) {}
    }

    private func refreshTodo(for id: UUID) {
        guard let sessionID = runtime.records[id]?.sessionID else {
            composer.setTodo(TodoList(), for: nil)
            return
        }
        let list = TodoStore(root: DataFolder.app.root).list(for: sessionID)
        composer.setTodo(list, for: sessionID)
    }

    private func modelGroups(from listed: [AgentAccount]) -> [ComposerChoiceSheet.Group] {
        let accounts = EnabledModels.accounts(from: listed)
        guard let id = chat?.id else { return [] }
        let choice = runtime.modelChoice(for: id)
        let selectedGroup = choice.group
        let selected = choice.single
        var sections: [ComposerChoiceSheet.Group] = []
        let saved = ModelGroupStore.groups.filter { !$0.members.isEmpty }
        if !saved.isEmpty {
            sections.append(.init(title: String(localized: "Model Groups"), choices: saved.map { group in
                ComposerChoiceSheet.Choice(title: group.name, subtitle: group.summaryText, isSelected: group.id == selectedGroup?.id) { [weak self] in
                    guard let self, self.chat?.id == id else { return }
                    self.runtime.setModelChoice(ChatModelChoice(group: group, single: nil), for: id)
                    self.configureModelChoice()
                }
            }))
        }
        return sections + accounts.map { account in
            ComposerChoiceSheet.Group(
                title: AccountNames.groupTitle(for: account),
                choices: (account.models ?? []).map { model in
                    ComposerChoiceSheet.Choice(
                        title: model,
                        icon: ModelBrand.brand(for: model)?.icon ?? account.provider.icon ?? UIImage(systemName: "cpu"),
                        isSelected: account.provider == selected?.provider && model == selected?.model,
                    ) { [weak self] in
                        guard let self, self.chat?.id == id else { return }
                        let single = ComposerModelSelection.selection(of: model, in: account)
                        self.runtime.setModelChoice(ChatModelChoice(group: nil, single: single), for: id)
                        self.configureModelChoice()
                    }
                },
            )
        }
    }

    private func configureModelChoice() {
        guard let chat, WorkflowSettings.effective(chat.projectName, chat: chat.id).modelMode == .single,
              let record = runtime.records[chat.id], !record.summary.isWorking, !record.isSending,
              let sessionID = record.sessionID, record.task != nil else { return }
        let choice = runtime.modelChoice(for: chat.id)
        guard let provider = choice.provider, let model = choice.model else { return }
        var request = AgentConfigureRequest(sessionID: sessionID, provider: provider, model: model,
                                            reasoningEffort: choice.single?.effort, serviceTier: choice.single?.tier, modelLimits: choice.single?.limits)
        request.modelGroup = choice.group
        // A busy or closed session takes the same selection on the next prompt.
        Task { _ = try? await ApelinService.app.agentConfigure(request) }
    }

    @objc private dynamic func presentModelPicker() {
        guard let chat, presentedViewController == nil else { return }
        let sheet = ComposerChoiceSheet(heading: String(localized: "Model"), groups: [])
        modelSheet = sheet
        updateSpeedMenu(sheet)
        sheet.onRetry = { [weak self, weak sheet] in
            guard let self, let sheet, self.chat?.id == chat.id else { return }
            self.loadModelChoices(into: sheet, for: chat.id)
        }
        ComposerChoiceSheet.present(sheet, from: self, halfHeight: true)
        if let cached = AccountCatalogCache.shared.cachedAccounts {
            let groups = modelGroups(from: cached)
            if !groups.isEmpty {
                sheet.update(groups: groups)
                AccountCatalogCache.shared.warmUp()
                return
            }
        }
        loadModelChoices(into: sheet, for: chat.id)
    }

    private func loadModelChoices(into sheet: ComposerChoiceSheet, for id: UUID) {
        modelLoader?.cancel()
        sheet.setLoading(true)
        modelLoader = Task { [weak self, weak sheet] in
            guard let self, let sheet else { return }
            do {
                let listed = try await AccountCatalogCache.shared.accounts(forceRefresh: false)
                guard !Task.isCancelled, self.chat?.id == id,
                      self.presentedViewController === sheet,
                      !sheet.isBeingDismissed
                else { return }
                let groups = self.modelGroups(from: listed)
                guard !groups.isEmpty else {
                    sheet.setLoading(false, failure: String(localized: "Models Unavailable"))
                    return
                }
                sheet.update(groups: groups)
            } catch {
                guard !Task.isCancelled, self.chat?.id == id,
                      self.presentedViewController === sheet,
                      !sheet.isBeingDismissed
                else { return }
                sheet.setLoading(false, failure: error.readableMessage)
            }
        }
    }

    private func presentEffortPicker() {
        guard let selection = ChatModelChoice(summary: chat).single, !selection.supportedEfforts.isEmpty,
              presentedViewController == nil
        else { return }
        let current = selection.effort
        let choices = selection.supportedEfforts.map { effort in
            ComposerChoiceSheet.Choice(
                title: ComposerModelBar.title(for: effort),
                isSelected: effort == current,
            ) { [weak self] in
                ComposerModelPreferences.effort = effort
                self?.configureModelChoice()
            }
        }
        ComposerChoiceSheet.present(
            ComposerChoiceSheet(
                heading: String(localized: "Reasoning Effort"),
                groups: [ComposerChoiceSheet.Group(choices: choices)],
            ),
            from: self,
        )
    }

    @objc private dynamic func presentModelGroups() {
        guard presentedViewController == nil else { return }
        composer.closeControlPanel()
        view.endEditing(true)
        let groups = ModelGroupsController()
        groups.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak groups] _ in
            groups?.navigationController?.dismiss(animated: true)
        })
        present(UINavigationController(rootViewController: groups), animated: true)
    }

    @objc private dynamic func updateSpeedMenu(_ sheet: ComposerChoiceSheet) {
        let button = sheet.speedButton
        guard let chat, WorkflowSettings.effective(chat.projectName, chat: chat.id).modelMode == .single,
              let selection = runtime.modelChoice(for: chat.id).single,
              let tiers = selection.supportedTiers, !tiers.isEmpty else {
            button.menu = nil
            button.isHidden = true
            return
        }
        let current = selection.tier
        let options: [AgentServiceTier?] = [nil] + tiers.map { Optional($0) }
        let speed = String(localized: "Speed")
        let actions = options.map { tier in
            UIKit.UIAction(title: ComposerModelBar.title(for: tier), state: tier == current ? .on : .off) { [weak self, weak sheet] _ in
                guard let self, let sheet, self.chat?.id == chat.id, self.presentedViewController === sheet,
                      let live = self.runtime.modelChoice(for: chat.id).single,
                      live.provider == selection.provider, live.model == selection.model,
                      let supported = live.supportedTiers, !supported.isEmpty,
                      tier.map({ supported.contains($0) }) ?? true else { return }
                ComposerModelPreferences.tier = tier
                self.configureModelChoice()
            }
        }
        var config = UIButton.Configuration.tinted()
        config.image = UIImage(systemName: "hare")
        config.imagePadding = 6
        config.title = ComposerModelBar.title(for: current)
        config.cornerStyle = .capsule
        config.buttonSize = .small
        button.configuration = config
        button.accessibilityLabel = speed
        button.accessibilityValue = config.title
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.menu = UIMenu(title: speed, options: .singleSelection, children: actions)
        button.isHidden = false
    }

    private func previewAttachments(_ attachments: [ComposerAttachment], selectedID: UUID) {
        do { try present(ComposerAttachmentPreview.viewer(for: attachments, selectedID: selectedID), animated: true) }
        catch { presentNotice(title: "Unable to Preview Attachment", message: error.readableMessage) }
    }

    private func presentErrorIndicator(title: String, message: String, haptic: SPIndicatorHaptic, announce: Bool = true) {
        SPIndicator.present(title: title, message: message, preset: .error, haptic: haptic)
        if announce {
            UIAccessibility.post(notification: .announcement, argument: [title, message].joined(separator: ", "))
        }
    }

    private func applyModelSelection(from listed: [AgentAccount]) {
        if chat?.modelProvider != nil {
            updateModelSelection()
            return
        }
        let accounts = EnabledModels.accounts(from: listed)
        if let current = ComposerModelSelection.current {
            if let account = accounts.first(where: { $0.provider == current.provider && ($0.models ?? []).contains(current.model) }) {
                let refreshed = ComposerModelSelection.selection(of: current.model, in: account)
                if refreshed != current {
                    ComposerModelSelection.current = refreshed
                }
                return
            }
            guard !listed.contains(where: { $0.provider == current.provider && $0.signedIn && $0.models == nil }) else { return }
        }
        let preferred = ComposerModelSelection.current?.provider
        let fallback = accounts.first(where: { $0.provider == preferred }) ?? accounts.first
        guard let account = fallback, let model = account.models?.first else {
            if preferred != nil { ComposerModelSelection.current = nil }
            return
        }
        ComposerModelSelection.current = ComposerModelSelection.selection(of: model, in: account)
    }

    @objc dynamic func ensureModelSelection() {
        selectionCheck?.cancel()
        if AccountCatalogCache.shared.isFresh, let cached = AccountCatalogCache.shared.cachedAccounts {
            applyModelSelection(from: cached)
            return
        }
        selectionCheck = Task { [weak self] in
            guard let listed = try? await AccountCatalogCache.shared.accounts(forceRefresh: false), !Task.isCancelled else { return }
            self?.applyModelSelection(from: listed)
        }
    }

    /// A model disabled in Settings stops being the one the next message uses,
    /// and the chat channels hear the new list as the channel page does.
    @objc private dynamic func enabledModelsChanged() {
        ensureModelSelection()
        Task {
            await WeChatModelList.pushIfChanged()
            await ChannelLanguage.pushWeChatIfChanged()
        }
    }

    @objc dynamic func restoreDraft(for id: UUID) {
        guard chat?.id == id, let draft = runtime.records[id]?.draft else { return }
        composer.restore(draft: draft)
    }

    func unsentReturned(_ returned: DroppedMessages.Returned, to id: UUID) {
        let earlier = unsent[id] ?? (0, 0)
        unsent[id] = (earlier.messages + returned.messages, earlier.attachmentsLeftOut + returned.attachmentsLeftOut)
        sayUnsent()
    }

    @objc private dynamic func sayUnsent() {
        guard let chat, view.window != nil, UIApplication.shared.applicationState == .active,
              let returned = unsent.removeValue(forKey: chat.id) else { return }
        let title = String(localized: "\(returned.messages) Messages Not Sent")
        let message = returned.attachmentsLeftOut > 0
            ? String(localized: "\(returned.attachmentsLeftOut) attachments could not be put back")
            : String(localized: "Back in the input box")
        presentErrorIndicator(title: title, message: message, haptic: .warning)
    }

    @objc dynamic func beginTyping() {
        guard view.window != nil else { typesOnAppear = true; return }
        composer.beginEditing()
    }

    @objc dynamic func sendPrompt(_ text: String) {
        guard chat != nil else { return }
        onComposerSubmit(draft: ComposerDraft(text: text)) {}
    }

    @objc private dynamic func updateLatestMessageButton() {
        let hasPausedThought = visiblePausedThought != nil
        if latestButtonTargetsThought != hasPausedThought {
            latestButtonTargetsThought = hasPausedThought
            latestMessageButton.accessibilityLabel = hasPausedThought
                ? String(localized: "Back to Latest") : String(localized: "Scroll to latest message")
        }
        let showsLatest = hasPausedThought || (!holdsLatestMessage && distanceFromLatestMessage > 2)
        let alpha: CGFloat = showsLatest ? 1 : 0
        guard latestMessageButton.alpha != alpha else { return }
        latestMessageButton.isHidden = false
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.latestMessageButton.alpha = alpha
        } completion: { _ in
            self.latestMessageButton.isHidden = self.latestMessageButton.alpha == 0
        }
    }

    /// Whether the reader is moving a box inside a step — a thought or a
    /// command's output — rather than the transcript.
    @objc dynamic private var isReadingPanel: Bool {
        guard let panel = BlockScrollView.activeReader, panel.isReading else { return false }
        return panel.isDescendant(of: messageList)
    }

    /// The open thought the reader scrolled away from while it is on screen:
    /// the list stops following the turn while one is showing and the latest
    /// button offers to bring it back.
    @objc dynamic private var visiblePausedThought: ChatThoughtRow? {
        guard let thought = pausedThought, thought.needsThoughtScrollToLatest,
              thought.window != nil else { return nil }
        var view: UIView? = thought
        while let ancestor = view, ancestor !== messageList {
            guard !ancestor.isHidden else { return nil }
            view = ancestor.superview
        }
        guard view === messageList else { return nil }
        let viewport = messageList.bounds.inset(by: messageList.adjustedContentInset)
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        return thought.convert(thought.bounds, to: messageList).intersects(viewport) ? thought : nil
    }

    /// An open thought's box paused or resumed following its newest words.
    /// The transcript stops following the turn while the reader is down there
    /// in the box, so its own growth never moves the list under them.
    @objc dynamic private func thoughtScrollFollowingChanged(_ thought: ChatThoughtRow) {
        if thought.needsThoughtScrollToLatest {
            guard thought.isDescendant(of: messageList) else { return }
            if pausedThought !== thought, thought.window != nil {
                followedTurn = nil
                holdsLatestMessage = false
            }
            pausedThought = thought
        } else if pausedThought === thought {
            pausedThought = nil
        }
        updateLatestMessageButton()
    }

    /// The latest button: lets a paused thought fill itself again and follow
    /// its newest words, else goes back to the newest output.
    @objc dynamic private func revealLatestFromButton() {
        let thought = visiblePausedThought
        if let thought {
            thought.resumeThoughtScrollFollowing()
            if pausedThought === thought { pausedThought = nil }
        }
        if resumeFollowingAtLatest(requestedByButton: true) || thought != nil {
            updateLatestMessageButton()
        } else {
            revealLatestMessage()
        }
    }

    /// A drag resumes only if it reached the end. The button explicitly asks
    /// to follow, so it can take ownership before the list measures its end.
    @discardableResult
    @objc dynamic private func resumeFollowingAtLatest(requestedByButton: Bool) -> Bool {
        guard chat?.isWorking == true, let turnMessage, !isReadingPanel,
              visiblePausedThought == nil,
              requestedByButton || distanceFromLatestMessage <= 2 else { return false }
        followedTurn = turnMessage
        holdsLatestMessage = true
        readingPlace = nil
        if requestedByButton { messageList.cancelCurrentScrolling() }
        scrollToLatest()
        return true
    }

    /// Preserve the tapped row's position when reading the transcript, but
    /// let a disclosure at the live tail grow above the composer.
    @objc dynamic private func resizeProcess(anchoredAt id: ChatMessage.ID, change: () -> Void) {
        guard !isResizingProcess else { return }
        let keepsFollowing = followedTurn != nil && chat?.isWorking == true
            && !isReadingPanel && visiblePausedThought == nil
            && !messageList.isTracking && !messageList.isDragging && !messageList.isDecelerating
            && (holdsLatestMessage || distanceFromLatestMessage <= 2)
        isResizingProcess = true
        defer {
            isResizingProcess = false
            if keepsFollowing { scrollToLatest() }
            updateLatestMessageButton()
        }
        if !keepsFollowing { followedTurn = nil }
        holdsLatestMessage = keepsFollowing
        readingPlace = nil
        needsInitialScroll = false
        messageList.cancelCurrentScrolling()
        let offset = messageList.contentOffset
        let top = messageList.rectForRow(with: id).minY
        UIView.performWithoutAnimation {
            change()
            messageList.layoutIfNeeded()
            let newTop = messageList.rectForRow(with: id).minY
            let y = min(
                max(offset.y + newTop - top, messageList.minimumContentOffset.y),
                messageList.maximumContentOffset.y,
            )
            if abs(messageList.contentOffset.y - y) > 0.5 {
                messageList.setContentOffset(CGPoint(x: offset.x, y: y), animated: false)
                messageList.layoutIfNeeded()
            }
        }
    }

    // MARK: - ComposerView.Delegate

    func onComposerSubmit(draft: ComposerDraft, completion: @escaping @MainActor () -> Void) {
        guard let chat else { completion(); return }
        // Complete synchronously so an oversized restored draft stays in the editor.
        guard AgentPromptRequest.acceptsFileSizes(draft.attachments.map(\.data.count), limitMB: ComposerBehavior.attachmentLimitMB) else {
            completion()
            presentNotice(title: "Unable to Send Message", message: ComposerBehavior.attachmentLimitMessage())
            return
        }
        let status = runtime.workflowStatus(chat.id)
        switch submissionSettings(chat, draft).route(status: status, running: runtime.runsTurn(chat.id)) {
        case let .supplement(request):
            submitMessage(draft, workflow: request, completion: completion)
        case .blocked:
            completion()
            presentNotice(title: "Collaborative Workflow", message: String(localized: "Finish or cancel the current workflow first."))
        case .ordinary:
            guard chat.modelGroupID == nil || runtime.modelChoice(for: chat.id).group != nil else {
                completion()
                presentNotice(title: "Unable to Send Message", message: String(localized: "Select Model"))
                return
            }
            submitMessage(draft, workflow: nil, completion: completion)
        case .workflow:
            // Synchronous completion leaves the editor intact until confirmation.
            completion()
            startWorkflow(draft, in: chat)
        }
    }

    private func submissionSettings(_ chat: ChatSummary, _ draft: ComposerDraft) -> WorkflowSettings {
        let settings = WorkflowSettings.effective(chat.projectName, chat: chat.id)
        if !settings.enabled, chat.projectName != nil, draft.attachments.isEmpty,
           ComposerModeStore.mode(for: chat.id) == .plan, runtime.modelChoice(for: chat.id).single != nil {
            return WorkflowSettings(singlePlan: true)
        }
        return settings
    }

    private var checkingWorkflow = false

    private func canChangeWorkflow(_ id: UUID) -> Bool {
        chat?.id == id && !workflowActive(id) && runtime.records[id]?.summary.isWorking == false
    }

    private func startWorkflow(_ draft: ComposerDraft, in chat: ChatSummary) {
        guard !checkingWorkflow, presentedViewController == nil else { return }
        guard canChangeWorkflow(chat.id) else {
            presentNotice(title: "Collaborative Workflow", message: String(localized: "Finish or cancel the current workflow first."))
            return
        }
        guard let draft = draft.submission else {
            presentNotice(title: "Enter text or add an attachment first", message: String(localized: "Collaborative Workflow"))
            return
        }
        let editor = composer.draft
        let settings = submissionSettings(chat, draft)
        let openingMode = settings.modelMode
        let single = runtime.modelChoice(for: chat.id).single.map { WorkflowModel(provider: $0.provider, model: $0.model) }
        let modelNotice = settings.modelMode == .single
            ? String(localized: "Choose an available chat model before starting the workflow.")
            : String(localized: "Use the workflow button to select an available model for each stage.")
        guard let stages = settings.resolvedStages(single: single) else {
            presentNotice(title: "Collaborative Workflow", message: modelNotice)
            return
        }
        let revision = runtime.workflowStatus(chat.id)?.revision
        let current: @MainActor (ChatController) -> Bool = { page in
            let settings = page.submissionSettings(chat, draft)
            let currentSingle = page.runtime.modelChoice(for: chat.id).single.map { WorkflowModel(provider: $0.provider, model: $0.model) }
            let live = page.composer.draft
            return page.canChangeWorkflow(chat.id) && settings.modelMode == openingMode && settings.matches(
                stages, single: currentSingle, editor: editor, live: live, revision: revision, current: page.runtime.workflowStatus(chat.id)?.revision,
            )
        }
        checkingWorkflow = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.checkingWorkflow = false }
            let choices = await self.workflowChoices()
            guard current(self), self.presentedViewController == nil else { return }
            guard settings.available(in: choices, single: single) else {
                self.presentNotice(title: "Collaborative Workflow", message: modelNotice)
                return
            }
            var request = WorkflowRequest(action: .start, design: stages[0], implementation: stages[1], review: stages[2])
            request.revision = revision
            let labels = [ComposerMode.plan.pillTitle, ComposerMode.build.pillTitle, String(localized: "Review")]
            let names = labels.indices.map { labels[$0] + ": " + stages[$0].provider.displayName + " / " + stages[$0].model }
            let warning = String(localized: "Providers may receive chat, attachments, project context and long-term memory. Automatic batches may incur extra charges.")
            let title = String(localized: "Start Workflow")
            let body = [warning, names.joined(separator: "\n"), draft.confirmation].joined(separator: "\n\n")
            let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, request] _ in
                guard let self, current(self) else { return }
                self.submitMessage(draft, workflow: request) {}
                if draft.id == editor.id { self.restoreDraft(for: chat.id) }
            })
            self.present(alert, animated: true)
        }
    }

    private func submitMessage(_ draft: ComposerDraft, workflow: WorkflowRequest?, completion: @escaping @MainActor () -> Void) {
        guard let chat else { completion(); return }
        ConversationNotices.shared.requestAuthorizationIfNeeded()
        let sending = runtime.submit(draft, to: chat.id, workflow: workflow)
        if let row = messages.last, row.id == draft.id, row.isQueued {
            revealLatestMessage()
        }
        Task {
            defer { completion() }
            do { try await sending.value }
            catch is CancellationError {}
            catch {
                if let reason = (error as? ApelinError)?.reason, let cause = ChatFailure.title(for: reason) {
                    presentErrorIndicator(title: String(localized: "Message Not Sent"), message: cause, haptic: .error)
                } else {
                    presentNotice(title: "Unable to Send Message", message: error.readableMessage)
                }
            }
        }
    }

    private func workflowMenu(_ id: UUID, project: String?) -> UIMenu {
        UIMenu(title: String(localized: "Collaborative Workflow"), image: ComposerModelBar.workflowIcon(true), children: [
            workflowOptions(id, project: project, quick: false),
        ])
    }

    @objc(apelin_confirmQueueRetry:) private dynamic func confirmQueueRetry(_ id: UUID) {
        guard chat?.id == id, let sessionID = runtime.records[id]?.sessionID,
              let status = runtime.workflowStatus(id), ["design", "implementation", "review"].contains(status.phase) else { return }
        let title = String(localized: "Retry")
        let stages = [status.choices.design, status.choices.implementation, status.choices.review]
        let labels = [ComposerMode.plan.pillTitle, ComposerMode.build.pillTitle, String(localized: "Review")]
        let models = zip(labels, stages).map { label, stage in
            label + ": " + stage.provider.displayName + " / " + stage.model
        }.joined(separator: "\n")
        var parts = [String(localized: "Providers may receive chat, attachments, project context and long-term memory. Automatic batches may incur extra charges."), models]
        if let checkpoint = status.checkpoint {
            parts.append(String(localized: "Continue from this partially modified version?") + "\n" + checkpoint)
        }
        let alert = UIAlertController(title: title, message: parts.joined(separator: "\n\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
            guard let self, self.chat?.id == id, self.runtime.records[id]?.sessionID == sessionID,
                  self.runtime.transcript(id).pendingQueue.paused else { return }
            guard self.runtime.workflowStatus(id)?.revision == status.revision else {
                self.presentNotice(title: "Collaborative Workflow", message: String(localized: "Refresh Workflow Status"))
                return
            }
            var request = WorkflowRequest(action: .retry, design: stages[0], implementation: stages[1], review: stages[2])
            request.revision = status.revision
            self.submitMessage(ComposerDraft(text: title), workflow: request) {}
        })
        present(alert, animated: true)
    }

    private func workflowActive(_ id: UUID) -> Bool {
        guard let status = runtime.workflowStatus(id) else { return false }
        return status.phase != "ended"
    }

    private var displayedCollaboration: Bool?
    @objc private func refreshWorkflowMode() {
        guard let chat else { return }
        let multi = WorkflowSettings.effective(chat.projectName, chat: chat.id).modelMode == .multi
        guard displayedCollaboration != multi else { return }
        displayedCollaboration = multi
        composer.modelBar.setWorkflowMode(multi)
    }

    private func workflowChoices() async -> [WorkflowModel] {
        let accounts = (try? await AccountCatalogCache.shared.accounts(forceRefresh: false)) ?? []
        return EnabledModels.accounts(from: accounts).flatMap { account in
            (account.models ?? []).map { WorkflowModel(provider: account.provider, model: $0) }
        }
    }

    private func workflowOptions(_ id: UUID, project: String?, quick: Bool) -> UIDeferredMenuElement {
        UIDeferredMenuElement.uncached { [weak self] finish in
            Task { @MainActor in
                guard let self else { finish([]); return }
                let choices = await self.workflowChoices()
                guard self.chat?.id == id else { finish([]); return }
                finish(self.workflowItems(id, project: project, choices: choices, quick: quick))
            }
        }
    }

    private func workflowItems(_ id: UUID, project: String?, choices: [WorkflowModel], quick: Bool) -> [UIMenuElement] {
        let active = WorkflowSettings.effective(project, chat: id)
        let labels = [ComposerMode.plan.pillTitle, ComposerMode.build.pillTitle, String(localized: "Review")]
        let describe: (WorkflowModel) -> String = { $0.provider.displayName + " / " + $0.model }
        let locked = project == nil || !canChangeWorkflow(id)
        if !quick {
            return workflowActions(id, project: project, choices: choices, labels: labels, describe: describe, locked: locked)
        }
        let modes = [false, true].map { multi in
            UIKit.UIAction(title: multi ? String(localized: "Multi-Model") : String(localized: "Single Model"),
                           image: ComposerModelBar.workflowIcon(multi),
                           attributes: locked ? .disabled : (multi ? .keepsMenuPresented : []),
                           state: active.modelMode == (multi ? .multi : .single) ? .on : .off) { [weak self] _ in
                guard let self, let project, self.canChangeWorkflow(id) else { return }
                var next = WorkflowSettings.effective(project, chat: id)
                next.modelMode = multi ? .multi : .single
                next.save(project: project, chat: id)
                if multi {
                    self.composer.modelBar.workflowButton.contextMenuInteraction?.updateVisibleMenu { [weak self] menu in
                        guard let self, self.chat?.id == id else { return menu }
                        return menu.replacingChildren(self.workflowItems(id, project: project, choices: choices, quick: true))
                    }
                }
            }
        }
        var items: [UIMenuElement] = [UIMenu(options: .displayInline, children: modes)]
        if active.modelMode == .multi, let project {
            for i in labels.indices {
                let models = choices.map { choice in
                    UIKit.UIAction(title: describe(choice), attributes: locked ? .disabled : [],
                                   state: active.stages[i] == choice ? .on : .off) { [weak self] _ in
                        guard let self, self.canChangeWorkflow(id) else { return }
                        var next = WorkflowSettings.effective(project, chat: id)
                        guard next.modelMode == .multi else { return }
                        next.stages[i] = choice
                        next.save(project: project, chat: id)
                    }
                }
                items.append(UIMenu(title: labels[i], subtitle: active.stages[i].map(describe), children: models))
            }
        }
        if project != nil || workflowActive(id) { items.append(workflowMenu(id, project: project)) }
        return items
    }

    private func workflowActions(_ id: UUID, project: String?, choices: [WorkflowModel], labels: [String],
                                 describe: (WorkflowModel) -> String, locked: Bool) -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        let active = WorkflowSettings.effective(project, chat: id)
        let status = runtime.workflowStatus(id)
        let single = runtime.modelChoice(for: id).single.map { WorkflowModel(provider: $0.provider, model: $0.model) }
        let configured = active.resolvedStages(single: single) ?? []
        let valid = active.available(in: choices, single: single)
        let frozen = status.map { [$0.choices.design, $0.choices.implementation, $0.choices.review] }
        let placeholder = WorkflowModel(provider: .openAI, model: "")
        let models = frozen ?? (valid ? configured : Array(repeating: placeholder, count: 3))
        func summary(_ stages: [WorkflowModel]) -> String {
            labels.indices.map { labels[$0] + ": " + describe(stages[$0]) }.joined(separator: "\n")
        }
        if let status {
            let phases = ["design": labels[0], "implementation": labels[1], "review": labels[2],
                          "approval": String(localized: "Waiting for Approval"), "decision": String(localized: "Awaiting Decision"),
                          "ended": String(localized: "Ended")]
            let phase = phases[status.phase] ?? status.phase
            let details = ([summary(models)] + [status.checkpoint].compactMap { $0 } + status.issues).joined(separator: "\n\n")
            items.insert(UIKit.UIAction(title: String(localized: "Status"), subtitle: phase) { [weak self] _ in
                guard let self, self.chat?.id == id else { return }
                let alert = UIAlertController(title: phase, message: details, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "Close"), style: .default))
                self.present(alert, animated: true)
            }, at: 0)
        }
        let refresh = String(localized: "Refresh Workflow Status")
        items.append(UIKit.UIAction(title: refresh, image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            guard let self, self.chat?.id == id else { return }
            let request = WorkflowRequest(action: .status, design: models[0], implementation: models[1], review: models[2])
            self.submitMessage(ComposerDraft(text: refresh), workflow: request) {}
        })

        let issues = status?.phase == "decision" ? status?.issues ?? [] : []
        var selected = Set<Int>()
        let replace = String(localized: "Replace Workflow Models")
        func command(_ action: WorkflowAction, _ title: String, change: Bool = false) -> UIKit.UIAction {
            let stages = change || action == .start ? configured : models
            var request = WorkflowRequest(action: action, design: stages[0], implementation: stages[1], review: stages[2])
            request.revision = status?.revision
            if change { request.changeModels = true }
            var parts = [summary(stages)]
            if action != .cancel && action != .accept {
                parts.insert(String(localized: "Providers may receive chat, attachments, project context and long-term memory. Automatic batches may incur extra charges."), at: 0)
                if change { parts.insert(replace, at: 0) }
                if action != .start, let checkpoint = status?.checkpoint {
                    parts.append(String(localized: "Continue from this partially modified version?") + "\n" + checkpoint)
                }
            }
            let body = parts.joined(separator: "\n\n")
            return UIKit.UIAction(title: title, attributes: action == .cancel ? .destructive : []) { [weak self, request] _ in
                guard let self, self.chat?.id == id else { return }
                let picked = action == .repair ? selected.sorted().map { issues[$0] }.joined(separator: "\n") : ""
                let useDraft = action == .start || action == .revise || (action == .repair && picked.isEmpty)
                let editor = useDraft ? self.composer.draft : ComposerDraft(text: picked.isEmpty ? title : picked)
                guard let draft = editor.submission else {
                    self.presentNotice(title: "Enter text or add an attachment first", message: title)
                    return
                }
                let message = body + (useDraft || !picked.isEmpty ? "\n\n" + draft.confirmation : "")
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
                alert.addAction(UIAlertAction(title: change ? replace : title, style: .default) { [weak self] _ in
                    guard let self, self.chat?.id == id else { return }
                    if useDraft {
                        let live = self.composer.draft
                        guard live.id == editor.id, live.text == editor.text, live.attachments == editor.attachments else { return }
                    }
                    self.submitMessage(draft, workflow: request) {}
                    if useDraft { self.restoreDraft(for: id) }
                })
                self.present(alert, animated: true)
            }
        }
        guard let status, status.phase != "ended" else {
            if active.enabled && valid && !locked {
                items.append(UIKit.UIAction(title: String(localized: "Start Workflow")) { [weak self] _ in
                    guard let self, let chat = self.chat, chat.id == id else { return }
                    self.startWorkflow(self.composer.draft, in: chat)
                })
            }
            return items
        }
        var operations: [(WorkflowAction, String)] = []
        switch status.phase {
        case "approval":
            operations = [(.approve, String(localized: "Approve") + " " + ComposerMode.plan.pillTitle), (.revise, String(localized: "Edit") + " " + ComposerMode.plan.pillTitle)]
        case "decision":
            for index in issues.indices {
                items.append(UIKit.UIAction(title: issues[index], attributes: .keepsMenuPresented) { row in
                    if !selected.insert(index).inserted { selected.remove(index) }
                    row.state = selected.contains(index) ? .on : .off
                })
            }
            operations = [(.repair, String(localized: "Fix Selected Issues"))]
            items.append(command(.accept, String(localized: "Accept and Finish")))
        case "design", "implementation", "review":
            operations = [(.retry, String(localized: "Retry"))]
        default: break
        }
        items += operations.map { command($0.0, $0.1) }
        if valid, configured != models, !operations.isEmpty {
            items.append(UIMenu(title: replace, children: operations.map { command($0.0, $0.1, change: true) }))
        }
        items.append(command(.cancel, String(localized: "Cancel Workflow")))
        return items
    }

    @objc dynamic func onComposerBeginEditing() {
        ensureModelSelection()
    }

    func onComposerUpdateDraft(_ draft: ComposerDraft) {
        guard let chat else { return }
        if awaitingHydration == chat.id {
            guard !draft.text.isEmpty || !draft.attachments.isEmpty else { return }
            awaitingHydration = nil
        }
        runtime.saveDraft(draft, for: chat.id)
    }

    private func restoreLoadedDraftIfNeeded(for id: UUID) {
        guard awaitingHydration == id else { return }
        awaitingHydration = nil
        if let draft = runtime.records[id]?.draft, !draft.text.isEmpty || !draft.attachments.isEmpty {
            composer.restore(draft: draft)
        }
    }

    func onComposerImport(_ action: ComposerImportAction) {
        let (requiresDraft, isExternal): (Bool, Bool) = switch action {
        case .externalFiles: (true, true)
        case .files: (true, false)
        default: (false, false)
        }
        guard let chat, isExternal || presentedViewController == nil else { return }
        if requiresDraft, awaitingHydration == chat.id {
            Task { [weak self] in
                let loaded = await self?.runtime.ensureLoaded(chat.id) ?? false
                guard let self else { return }
                guard self.chat?.id == chat.id else {
                    if case .externalFiles = action {
                        presentErrorIndicator(title: String(localized: "Unable to Import File"), message: String(localized: "The draft changed. Select the file again."), haptic: .warning)
                    }
                    return
                }
                guard loaded else {
                    presentErrorIndicator(title: String(localized: "Unable to Import File"), message: String(localized: "Unable to Load Chats"), haptic: .error)
                    return
                }
                restoreLoadedDraftIfNeeded(for: chat.id)
                onComposerImport(action)
            }
            return
        }
        let draftID = composer.draft.id
        var reportedDraftChange = false
        var reportedLimit = false
        let existingSizes = composer.draft.attachments.map(\.data.count)
        let importer = ComposerAttachmentImport(presenter: self, existingSizes: existingSizes) { [weak self] item in
            guard let self else { return }
            let active = self.chat?.id == chat.id && composer.draft.id == draftID
            guard var draft = active ? composer.draft : runtime.records[chat.id]?.draft, draft.id == draftID else {
                if !reportedDraftChange {
                    reportedDraftChange = true
                    AttachmentFileReader.log.notice("Attachment rejected: draft changed")
                    presentErrorIndicator(title: String(localized: "Unable to Import File"), message: String(localized: "The draft changed. Select the file again."), haptic: .warning)
                }
                return
            }
            let sizes = draft.attachments.map(\.data.count) + [item.data.count]
            guard AgentPromptRequest.acceptsFileSizes(sizes, limitMB: ComposerBehavior.attachmentLimitMB) else {
                if !reportedLimit {
                    reportedLimit = true
                    presentErrorIndicator(title: String(localized: "Unable to Import File"), message: ComposerBehavior.attachmentLimitMessage(), haptic: .warning)
                }
                return
            }
            if active {
                composer.insertAttachment(item)
            } else {
                draft.attachments.append(item)
                runtime.saveDraft(draft, for: chat.id)
            }
            AttachmentFileReader.log.notice("Attachment accepted, active draft: \(active, privacy: .public)")
        }
        if !isExternal { attachmentImport = importer }
        importer.perform(action)
    }

    func onComposerPreviewAttachment(_ attachment: ComposerAttachment) {
        previewAttachments([attachment], selectedID: attachment.id)
    }

    func onComposerRecallLastMessage() {
        guard let lastUser = messages.last(where: { $0.role == .user && !$0.isQueued && (!$0.text.isEmpty || !$0.attachments.isEmpty) }) else { return }
        editAndResend(lastUser)
    }

    // MARK: - UIScrollViewDelegate

    @objc dynamic func scrollViewWillBeginDragging(_: UIScrollView) {
        (holdsLatestMessage, readingPlace, followedTurn) = (false, nil, nil)
    }

    @objc dynamic func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            resumeFollowingAtLatest(requestedByButton: false)
        }
    }

    @objc dynamic func scrollViewDidEndDecelerating(_: UIScrollView) {
        resumeFollowingAtLatest(requestedByButton: false)
    }

    @objc dynamic func scrollViewDidScroll(_: UIScrollView) {
        guard !isResizingProcess else { return }
        if holdsLatestMessage, distanceFromLatestMessage > 0.5 {
            scrollToLatest()
        }
        updateLatestMessageButton()
    }
}
