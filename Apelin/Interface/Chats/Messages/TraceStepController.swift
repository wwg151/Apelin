import Litext
import UIKit

/// Detail page for a single trace step (thought, tool call, or approval), updating as it streams.
///
/// While the model is still writing a thought, the page follows its newest
/// words: layout keeps the bottom in view until the reader drags away, and
/// puts the place back where they left it while they read further up.
final class TraceStepController: UIViewController, UIScrollViewDelegate {
    private struct ContentKey: Equatable {
        let source: String
        let callTitle: String?
        let size: UIContentSizeCategory
    }

    let stepID: UUID
    private var step: ChatMessage
    private let scrollView = UIScrollView()
    private let body = TextLabelView()
    private let latestButton = UIButton(type: .system)
    private var key: ContentKey?
    private var measured: (width: CGFloat, height: CGFloat)?

    private var isThought: Bool {
        if case .thinking = step.role { return true }
        return false
    }

    private var followsThought = true
    private var isReading = false
    private var pendingFollow = false
    private var pendingOffset: CGFloat?
    @objc dynamic private var applyingOffset = false
    @objc dynamic private var followScheduled = false

    init(step: ChatMessage, title: String) {
        stepID = step.id
        self.step = step
        super.init(nibName: nil, bundle: nil)
        self.title = title
        body.isSelectable = true
        body.isAccessibilityElement = true
        body.accessibilityTraits = .staticText
        body.delegate = ChatSelectionMenu.delegate
        apply(step)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(step:title:)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        scrollView.alwaysBounceVertical = true
        scrollView.delegate = self
        scrollView.addSubview(body)
        view.addSubview(scrollView)
        setContentScrollView(scrollView)
        configureLatestButton()
        if let saved = ChatThoughtScroll.state(for: step.id) {
            followsThought = saved.follows
            pendingFollow = saved.follows
            pendingOffset = saved.follows ? nil : saved.offset
        } else if isThought {
            followsThought = true
            pendingFollow = true
            pendingOffset = nil
        }
        scheduleFollow()
        updateLatestButton()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if pendingFollow || pendingOffset != nil {
            scheduleFollow()
        }
    }

    func show(_ step: ChatMessage) {
        self.step = step
        // Keep the bottom reachable while a finger or momentum is moving the
        // page; the end callback draws what arrived meanwhile.
        guard !isReading else { return }
        apply(step)
    }

    private func apply(_ step: ChatMessage) {
        let size = UIApplication.shared.preferredContentSizeCategory
        let next: ContentKey? = switch step.role {
        case .thinking: step.text.isEmpty ? nil : ContentKey(source: step.text, callTitle: nil, size: size)
        case .approval: step.approvalDetail.isEmpty ? nil : ContentKey(source: step.approvalDetail, callTitle: nil, size: size)
        default: step.detail.isEmpty ? nil : ContentKey(source: step.detail, callTitle: step.text, size: size)
        }
        guard next != key else {
            updateLatestButton()
            return
        }
        key = next
        measured = nil
        body.clearSelection()
        body.attributedText = next.map(Self.attributedText) ?? NSAttributedString()
        body.accessibilityLabel = body.attributedText.string
        guard isThought else {
            viewIfLoaded?.setNeedsLayout()
            updateLatestButton()
            return
        }
        if let saved = ChatThoughtScroll.state(for: step.id) {
            followsThought = saved.follows
        }
        pendingFollow = followsThought
        pendingOffset = followsThought ? nil : (ChatThoughtScroll.state(for: step.id)?.offset ?? scrollView.contentOffset.y)
        viewIfLoaded?.setNeedsLayout()
        scheduleFollow()
        updateLatestButton()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        show(step)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        let readable = view.readableContentGuide.layoutFrame
        guard readable.width > 0 else { return }
        let height = measured.flatMap { $0.width == readable.width ? $0.height : nil }
            ?? (key == nil ? 0 : ceil(body.sizeThatFits(CGSize(width: readable.width, height: 0)).height))
        measured = (readable.width, height)
        body.frame = CGRect(x: readable.minX, y: 16, width: readable.width, height: height)
        scrollView.contentSize = CGSize(width: view.bounds.width, height: height + 32)
        guard isThought, !isReading, view.window != nil, !applyingOffset else { return }
        if followsThought, abs(scrollView.contentOffset.y - bottomOffset) > 0.5 {
            pendingFollow = true
        }
        if pendingFollow || pendingOffset != nil {
            scheduleFollow()
        }
    }

    private var topOffset: CGFloat {
        -scrollView.adjustedContentInset.top
    }

    private var bottomOffset: CGFloat {
        max(topOffset, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
    }

    private func configureLatestButton() {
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
        latestButton.configuration = config
        latestButton.accessibilityLabel = String(localized: "Back to Latest")
        latestButton.isHidden = true
        latestButton.alpha = 0
        latestButton.addAction(UIAction { [weak self] _ in self?.resumeFollowing() }, for: .touchUpInside)
        latestButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(latestButton)
        NSLayoutConstraint.activate([
            latestButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            latestButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            latestButton.widthAnchor.constraint(equalToConstant: 44),
            latestButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func updateLatestButton() {
        let paused = isThought && !followsThought
        let alpha: CGFloat = paused ? 1 : 0
        guard latestButton.alpha != alpha else { return }
        if alpha > 0 {
            latestButton.isHidden = false
        }
        UIView.animate(
            withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction],
        ) {
            self.latestButton.alpha = alpha
        } completion: { _ in
            self.latestButton.isHidden = self.latestButton.alpha == 0
        }
    }

    @objc dynamic private func resumeFollowing() {
        guard isThought else { return }
        let bottom = bottomOffset
        followsThought = true
        ChatThoughtScroll.set(step.id, offset: bottom, follows: true)
        pendingOffset = nil
        pendingFollow = true
        applyScrollTarget()
        scheduleFollow()
        updateLatestButton()
    }

    /// Past the end of what fits, apply the target only after the label and
    /// scroll view have their new sizes.
    @objc dynamic private func scheduleFollow() {
        guard viewIfLoaded?.window != nil, !followScheduled else { return }
        followScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            followScheduled = false
            applyScrollTarget()
        }
    }

    @objc dynamic private func applyScrollTarget() {
        guard viewIfLoaded?.window != nil, isThought, !isReading,
              pendingFollow || pendingOffset != nil, !applyingOffset else { return }
        applyingOffset = true
        defer { applyingOffset = false }
        view.layoutIfNeeded()
        scrollView.layoutIfNeeded()
        guard scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        let bottom = bottomOffset
        let offset = pendingFollow ? bottom : min(max(pendingOffset ?? scrollView.contentOffset.y, topOffset), bottom)
        pendingFollow = false
        pendingOffset = nil
        if abs(scrollView.contentOffset.y - offset) > 0.5 {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: offset), animated: false)
        }
    }

    /// Only a drag or its deceleration can change the saved reading place.
    /// Layout and automatic offsets must not pause or restart following.
    func scrollViewWillBeginDragging(_: UIScrollView) {
        guard isThought else { return }
        isReading = true
        pendingFollow = false
        pendingOffset = nil
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isReading, !applyingOffset, isThought else { return }
        saveThoughtScrollPosition(scrollView.contentOffset.y)
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            endReading()
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        endReading()
    }

    private func endReading() {
        guard isReading else { return }
        isReading = false
        saveThoughtScrollPosition(scrollView.contentOffset.y)
        apply(step)
        updateLatestButton()
    }

    private func saveThoughtScrollPosition(_ offset: CGFloat) {
        guard isThought else { return }
        let bottom = bottomOffset
        let follows = offset >= bottom - 4
        let wasFollowing = followsThought
        followsThought = follows
        ChatThoughtScroll.set(step.id, offset: min(max(offset, topOffset), bottom), follows: follows)
        pendingFollow = follows
        pendingOffset = nil
        if follows != wasFollowing {
            updateLatestButton()
        }
    }

    private static func attributedText(for key: ContentKey) -> NSAttributedString {
        let bodyAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
        guard let title = key.callTitle else { return NSAttributedString(string: key.source, attributes: bodyAttrs) }
        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold),
            .foregroundColor: UIColor.secondaryLabel,
        ]
        let result = NSMutableAttributedString()
        for (index, section) in ToolCallDetail(detail: key.source, title: title).sections.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n\n", attributes: bodyAttrs))
            }
            if let label = section.name {
                result.append(NSAttributedString(string: label + "\n", attributes: nameAttrs))
            }
            result.append(NSAttributedString(string: section.value, attributes: bodyAttrs))
        }
        return result
    }
}

/// Where the reader left each thought's page, and whether the page follows
/// its newest words. Reopening the step reads it back, so the place survives
/// the sheet being dismissed rather than jumping to the top.
enum ChatThoughtScroll {
    struct State {
        var offset: CGFloat
        var follows: Bool
    }

    private static var states: [UUID: State] = [:]
    private static var order: [UUID] = []
    private static let limit = 128

    static func state(for id: UUID) -> State? {
        states[id]
    }

    static func set(_ id: UUID, offset: CGFloat, follows: Bool) {
        if states[id] == nil {
            order.append(id)
        }
        states[id] = State(offset: offset, follows: follows)
        while order.count > limit, let oldest = order.first {
            order.removeFirst()
            states[oldest] = nil
        }
    }
}
