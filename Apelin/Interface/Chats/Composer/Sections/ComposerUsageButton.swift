import UIKit

/// Automatic compaction in the composer's row: a ring with how full the
/// context is, in the colour of the level, tapped to change automatic
/// compaction or compact the conversation now.
final class ComposerUsageButton: UIControl {
    static let size: CGFloat = 26

    private let ring = ProgressRing()
    private let glyph = UIImageView()
    private let label = UILabel()
    private var fraction: Double = 0
    private var hasUsage = false
    private var isCompacting = false

    var tapAction: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = String(localized: "Automatic Compaction")

        ring.isUserInteractionEnabled = false
        addSubview(ring)

        label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.isUserInteractionEnabled = false
        addSubview(label)

        glyph.contentMode = .scaleAspectFit
        glyph.isUserInteractionEnabled = false
        addSubview(glyph)

        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(frame:)")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.size, height: Self.size)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.frame = bounds
        label.frame = bounds.insetBy(dx: 3, dy: 3)
        let side = bounds.width * 0.58
        glyph.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }

    func set(usage: ChatContextUsage?, compacting: Bool) {
        hasUsage = usage != nil
        fraction = usage?.fraction ?? 0
        isCompacting = compacting
        refresh()
    }

    private func refresh() {
        let on = Preferences.automaticCompression
        let threshold = Preferences.percentText(Preferences.compressionThreshold)
        var parts: [String] = [on ? String(localized: "On") : String(localized: "Off")]
        if on { parts.append(threshold) }
        if hasUsage { parts.append("\(Int((fraction * 100).rounded()))%") }
        if isCompacting { parts.append(String(localized: "Compressing context")) }
        accessibilityValue = parts.joined(separator: ", ")

        let level = ComposerPalette.contextLevel(fraction)
        tintColor = hasUsage ? level : (on ? .tintColor : .secondaryLabel)
        if isCompacting {
            ring.set(.working(fraction), animated: true)
            ring.isHidden = false
            label.isHidden = true
            glyph.isHidden = true
            ring.tintColor = tintColor
            return
        }
        ring.isHidden = hasUsage
        if hasUsage {
            ring.tintColor = tintColor
            ring.set(.progress(fraction), animated: true)
            label.text = "\(Int((fraction * 100).rounded()))%"
            label.textColor = tintColor
            label.isHidden = false
            glyph.isHidden = true
        } else {
            label.isHidden = true
            glyph.isHidden = false
            glyph.image = UIImage(
                systemName: on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            )?.withRenderingMode(.alwaysTemplate)
            glyph.tintColor = tintColor
        }
    }

    private var isTrackingTap = false

    @objc private func tapped() {
        guard !isTrackingTap else { return }
        isTrackingTap = true
        DispatchQueue.main.async { [weak self] in self?.isTrackingTap = false }
        tapAction()
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.4 : 1 }
    }

    override func accessibilityActivate() -> Bool {
        tapAction()
        return true
    }
}
