import ListViewKit
import UIKit

/// A summary in the transcript: its line over the steps it holds — a thought
/// folded to a line that opens into what the model said to itself
/// (`ChatThoughtRow`), a call as a line that opens into what it was told and
/// what it answered (`ChatToolCallRow`). Its trace's own page
/// (`TraceController`) is one long press away. The summary carrying the
/// output the run has received so far draws the count at the trailing end of
/// its title line, the title's first line fading out before it; a running
/// summary's newest call or thought is the line under it.
final class ChatActivityRow: ListRowView {
    /// A step inside was folded or unfolded: the list has to measure the row
    /// again.
    @objc dynamic var onToggle: (() -> Void)?
    @objc dynamic var onThoughtScrollChange: ((ChatThoughtRow) -> Void)?
    /// The reader asked for the trace's page, where a step is shown whole.
    @objc dynamic var onOpenPage: (() -> Void)?
    private let header = ThinkingStatusLabel()
    private final class Disclosure: UIView {
        var activate: (() -> Void)?

        override func accessibilityActivate() -> Bool {
            activate?()
            return true
        }
    }

    private let disclosure = Disclosure()
    private let chevron = UIImageView()
    private static let arrowSize: CGFloat = 14
    private static let arrowSpace: CGFloat = arrowSize + 6

    private static func canFold(_ message: ChatMessage) -> Bool {
        isReasoning(message) && !ChatActivityContent.steps(message).isEmpty
    }

    private static func title(for message: ChatMessage, foldable: Bool) -> String {
        guard foldable else { return ChatActivityContent.title(message) }
        return message.role.isThinking ? String(localized: "Running") : String(localized: "Completed")
    }

    @objc dynamic private func toggleProcess() {
        guard let message, Self.canFold(message) else { return }
        ChatTraceExpansion.setExpanded(turn: message.id, !ChatTraceExpansion.isExpanded(turn: message.id))
        show(message)
        onToggle?()
    }
    /// Holds the title, and while the count shows fades its first line out
    /// before it (`titleMask`), so a long title runs under the count rather
    /// than into it. The title's own mask is its shimmer.
    private let titleView = UIView()
    private let titleMask = CALayer()
    private let titleFade = CAGradientLayer()
    private let titleRest = CALayer()
    private let received = ReceivedTokensView()
    private let bannerView = ToolCallBannerView()
    /// The summary's steps, under the line the run's newest call is on.
    private let expansion = ChatTraceSteps()
    /// The summary shown: its steps are what the expansion draws.
    private var message: ChatMessage?
    /// The message this row shows: only a change to it animates, never the
    /// row taking another message out of the pool.
    @objc private dynamic var shownID: UUID?
    /// Whether the count is meant to be on screen, while it fades too.
    @objc private dynamic var showsReceived = false
    private static let sizingHeader = ThinkingStatusLabel()
    /// Between the title's fade and the count.
    private static let receivedSpacing: CGFloat = 6
    /// How far the title fades out before the count.
    private static let titleFadeWidth: CGFloat = 20

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleView.addSubview(header)
        addSubview(titleView)
        titleFade.colors = Self.opaqueFade
        titleRest.backgroundColor = UIColor.black.cgColor
        titleMask.addSublayer(titleFade)
        titleMask.addSublayer(titleRest)
        received.isHidden = true
        addSubview(received)
        bannerView.isHidden = true
        addSubview(bannerView)
        expansion.onExpansionChange = { [weak self] in self?.onToggle?() }
        expansion.onThoughtScrollChange = { [weak self] thought in self?.onThoughtScrollChange?(thought) }
        expansion.isHidden = true
        addSubview(expansion)
        chevron.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit
        chevron.isAccessibilityElement = false
        disclosure.addSubview(chevron)
        disclosure.isAccessibilityElement = true
        disclosure.accessibilityTraits = [.button, .header]
        disclosure.activate = { [weak self] in self?.toggleProcess() }
        disclosure.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleProcess)))
        addSubview(disclosure)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(openPage(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        header.onShownTextChange = { [weak self] _ in
            self?.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(frame:)")
    }

    func show(_ message: ChatMessage) {
        let isSameMessage = shownID == message.id
        shownID = message.id
        self.message = message
        header.animationIdentity = message.id
        let foldable = Self.canFold(message)
        let expanded = ChatTraceExpansion.isExpanded(turn: message.id)
        let title = Self.title(for: message, foldable: foldable)
        disclosure.isHidden = !foldable
        header.font = .preferredFont(forTextStyle: foldable ? .headline : .body)
        let angle: CGFloat = expanded ? .pi / 2 : (laysOutRightToLeft ? .pi : 0)
        let rotation = CGAffineTransform(rotationAngle: angle)
        if isSameMessage, foldable, chevron.transform != rotation, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.chevron.transform = rotation
            }
        } else if !isSameMessage || chevron.transform != rotation {
            chevron.layer.removeAllAnimations()
            chevron.transform = rotation
        }
        disclosure.accessibilityLabel = title
        disclosure.accessibilityHint = expanded ? String(localized: "Collapse") : String(localized: "Expand")
        header.isAccessibilityElement = !foldable
        header.text = title
        isAccessibilityElement = false
        header.accessibilityLabel = title.isEmpty ? nil : title
        var actions: [UIAccessibilityCustomAction] = []
        if Self.isReasoning(message) {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "View Thoughts")) { [weak self] _ in
                self?.onOpenPage?()
                return true
            })
        }
        header.accessibilityTraits = .staticText
        header.accessibilityCustomActions = actions.isEmpty ? nil : actions
        disclosure.accessibilityCustomActions = header.accessibilityCustomActions
        expansion.show(message)
        expansion.isHidden = !expansion.hasSteps
        let tokens = message.receivedTokens
        header.accessibilityValue = tokens.map(ReceivedTokensView.spoken)
        disclosure.accessibilityValue = header.accessibilityValue
        // The line under the summary is the run's current activity: the
        // thought it is writing now, else the call it is on. Both wear their
        // symbol.
        switch ChatActivityContent.line(message) {
        case let .thought(text)?:
            bannerView.show(
                .thought(ChatStreamPacing.text(of: message.id, newest: text, streaming: true)),
                animated: isSameMessage,
            )
            bannerView.isHidden = false
        case let .call(call, token)?:
            bannerView.show(.call(call, token: token), animated: isSameMessage)
            bannerView.isHidden = false
        case nil:
            bannerView.reset()
            bannerView.isHidden = true
        }
        header.isThinking = message.role.isThinking
        showReceived(tokens, settles: message.receivedSettles, animated: isSameMessage && !title.isEmpty)
        setNeedsLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        shownID = nil
        header.isThinking = false
        header.animationIdentity = nil
        header.text = nil
        header.accessibilityValue = nil
        showsReceived = false
        received.layer.removeAllAnimations()
        received.isHidden = true
        received.alpha = 1
        setTitleFade(false, animated: false)
        titleView.layer.mask = nil
        bannerView.reset()
        bannerView.isHidden = true
        expansion.isHidden = true
        expansion.alpha = 1
        expansion.transform = .identity
        message = nil
        onToggle = nil
        onThoughtScrollChange = nil
        onOpenPage = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let message else { return }
        let insets = ChatMessageRow.insets(for: bounds.width)
        let textWidth = max(1, bounds.width - insets.left - insets.right)
        let titleHeight = Self.titleHeight(for: message, width: textWidth)
        // The list has already fitted the steps to assign this row its bounds.
        // They are the last item: give them the remaining space rather than
        // fitting a second copy of the whole stack on the display path.
        let hasSteps = !expansion.isHidden && expansion.hasSteps
        let bannerHeight = Self.bannerHeight(for: message, width: textWidth)
        let layout = ChatActivityLayout(
            source: 0, title: titleHeight,
            banner: bannerView.isHidden ? 0 : bannerHeight, steps: hasSteps ? 1 : 0,
            top: insets.top, bottom: insets.bottom,
        )
        titleView.isHidden = titleHeight == 0
        let space = disclosure.isHidden ? 0 : Self.arrowSpace
        let x = insets.left + (laysOutRightToLeft ? space : 0)
        let padding: CGFloat = disclosure.isHidden ? 0 : 2
        titleView.frame = CGRect(x: x, y: layout.titleY + padding, width: max(1, textWidth - space), height: max(0, titleHeight - 2 * padding))
        if !disclosure.isHidden {
            let end = !bannerView.isHidden ? layout.bannerY : (hasSteps ? layout.stepsY : bounds.height)
            disclosure.frame = CGRect(x: 0, y: 0, width: bounds.width, height: end)
            let side = min(Self.arrowSize, textWidth)
            chevron.bounds.size = CGSize(width: side, height: side)
            chevron.center = CGPoint(
                x: insets.left + (laysOutRightToLeft ? side / 2 : textWidth - side / 2),
                y: titleView.frame.midY,
            )
        }
        header.frame = titleView.bounds
        layoutReceived(in: titleView.frame)
        if !bannerView.isHidden {
            let padding = ChatMessageRow.horizontalPadding
            bannerView.frame = CGRect(
                x: insets.left - padding, y: layout.bannerY,
                width: textWidth + padding * 2, height: bannerHeight,
            )
            bannerView.groundBleed = UIEdgeInsets(
                top: 0,
                left: max(0, bannerView.frame.minX),
                bottom: 0,
                right: max(0, bounds.width - bannerView.frame.maxX),
            )
        }
        let stepsHeight = hasSteps ? max(0, bounds.height - layout.stepsY - insets.bottom) : 0
        expansion.frame = expansion.isHidden ? .zero : CGRect(
            x: insets.left, y: layout.stepsY, width: textWidth, height: stepsHeight,
        )
    }

    /// The activity line's height for what `message` will draw there: one
    /// line's worth, or more where a reason wraps. `width` is the reading
    /// width, before the banner's ground bleeds past it.
    private static func bannerHeight(for message: ChatMessage, width: CGFloat) -> CGFloat {
        guard let content = ChatActivityContent.line(message) else { return 0 }
        return ToolCallBannerView.height(for: content, width: width + ChatMessageRow.horizontalPadding * 2)
    }

    /// Across the title's first line, drawn at its trailing end; the title
    /// fades out before it, however long the title is.
    @objc dynamic private func layoutReceived(in content: CGRect) {
        guard !received.isHidden else { return }
        let line = ceil(header.font.lineHeight)
        let height = received.lineHeight
        received.frame = CGRect(
            x: content.minX,
            y: titleView.frame.minY + ((line - height) / 2).rounded(),
            width: content.width,
            height: height,
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = titleView.bounds
        titleMask.frame = bounds
        titleFade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(line, bounds.height))
        titleRest.frame = CGRect(x: 0, y: titleFade.frame.maxY, width: bounds.width,
                                 height: max(0, bounds.height - titleFade.frame.maxY))
        // measured from the title's leading edge, whichever side that is
        let width = max(bounds.width, 1)
        let end = min(max((bounds.width - received.contentWidth - Self.receivedSpacing) / width, 0), 1)
        titleFade.locations = [NSNumber(value: Double(max(end - Self.titleFadeWidth / width, 0))), NSNumber(value: Double(end))]
        titleFade.startPoint = CGPoint(x: laysOutRightToLeft ? 1 : 0, y: 0.5)
        titleFade.endPoint = CGPoint(x: laysOutRightToLeft ? 0 : 1, y: 0.5)
        CATransaction.commit()
    }

    private static let opaqueFade = [UIColor.black.cgColor, UIColor.black.cgColor]
    private static let clearingFade = [UIColor.black.cgColor, UIColor.clear.cgColor]

    /// The title's first line fading before the count, or whole.
    @objc dynamic private func setTitleFade(_ fades: Bool, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        titleFade.colors = fades ? Self.clearingFade : Self.opaqueFade
        CATransaction.commit()
    }

    /// On the same summary the count climbs to each figure — from nothing
    /// when it appears — in five seconds while the summary runs and half a
    /// second once the reply after it has begun, and fades in and out. On
    /// another summary, off screen or under Reduce Motion it is there, or
    /// gone, at once.
    private func showReceived(_ tokens: Int?, settles: Bool, animated: Bool) {
        let moves = animated && window != nil && !UIAccessibility.isReduceMotionEnabled
        if let tokens {
            if !moves || !showsReceived {
                received.show(tokens)
            } else {
                received.climb(to: tokens, within: settles ? TokenClimb.settling : TokenClimb.running)
            }
        }
        let shows = tokens != nil
        guard shows != showsReceived else { return }
        showsReceived = shows
        received.layer.removeAllAnimations()
        if shows {
            received.isHidden = false
            titleView.layer.mask = titleMask
            // in place before it fades in, not moving in from elsewhere
            setNeedsLayout()
            layoutIfNeeded()
            received.alpha = moves ? 0 : 1
            setTitleFade(true, animated: moves)
            if moves {
                UIView.animate(withDuration: 0.2) { self.received.alpha = 1 }
            }
        } else if moves {
            setTitleFade(false, animated: true)
            UIView.animate(withDuration: 0.2) {
                self.received.alpha = 0
            } completion: { _ in
                guard !self.showsReceived else { return }
                self.received.isHidden = true
                self.received.alpha = 1
                self.titleView.layer.mask = nil
            }
        } else {
            received.isHidden = true
            received.alpha = 1
            setTitleFade(false, animated: false)
            titleView.layer.mask = nil
        }
    }

    static func height(for message: ChatMessage, width: CGFloat) -> CGFloat {
        let insets = ChatMessageRow.insets(for: width)
        let width = max(1, width - insets.left - insets.right)
        return ChatActivityLayout(
            source: 0,
            title: titleHeight(for: message, width: width),
            banner: bannerHeight(for: message, width: width),
            steps: ChatTraceSteps.height(for: message, width: width),
            top: insets.top, bottom: insets.bottom,
        ).height
    }

    private static func titleHeight(for message: ChatMessage, width: CGFloat) -> CGFloat {
        let foldable = canFold(message)
        let title = Self.title(for: message, foldable: foldable)
        let width = max(1, width - (foldable ? arrowSpace : 0))
        let hasTokens = message.receivedTokens != nil
        guard !title.isEmpty || hasTokens else { return 0 }
        sizingHeader.font = .preferredFont(forTextStyle: foldable ? .headline : .body)
        sizingHeader.text = title
        let height = title.isEmpty ? 0 : ceil(
            sizingHeader.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height,
        )
        let contentHeight = max(height, hasTokens ? ceil(sizingHeader.font.lineHeight) : 0)
        // The collapsed row includes one block of spacing across both insets.
        return foldable ? max(44 - ChatMarkdownView.blockSpacing, contentHeight + 4) : contentHeight
    }

    private static func isReasoning(_ message: ChatMessage) -> Bool {
        if case .thinking = message.role {
            return true
        }
        return false
    }

    /// The trace's own page, where a step is shown whole and copied.
    @objc dynamic private func openPage(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, onOpenPage != nil else { return }
        onOpenPage?()
    }
}

/// A touch inside the steps belongs to the call under it, never to the
/// summary over it: opening one call must not fold away the others.
extension ChatActivityRow: UIGestureRecognizerDelegate {
    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view else { return true }
        return !(view === expansion || view.isDescendant(of: expansion))
    }
}
