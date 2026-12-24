import UIKit

final class ComposerContextPanel: UIView {
    private let stack = UIStackView()
    private let usage = UILabel()
    private let meter = UIProgressView(progressViewStyle: .default)
    private let compact = UIButton(type: .system)
    private let automatic = UISwitch()
    private let threshold = UISlider()
    private let percent = UILabel()
    var onCompact: (() -> Void)?
    var onChanged: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        stack.axis = .vertical
        stack.spacing = 6
        addSubview(stack)
        let label = UILabel()
        label.text = String(localized: "Automatic Compaction")
        for item in [usage, label, percent] {
            item.font = .preferredFont(forTextStyle: .footnote)
            item.adjustsFontForContentSizeCategory = true
            item.numberOfLines = 0
        }
        automatic.accessibilityLabel = label.text
        label.isAccessibilityElement = false
        threshold.accessibilityLabel = String(localized: "Compression Trigger Threshold")
        percent.isAccessibilityElement = false
        compact.setContentCompressionResistancePriority(.required, for: .horizontal)
        percent.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(meter)
        for pair in [[usage, compact], [label, automatic], [threshold, percent]] as [[UIView]] {
            let row = UIStackView(arrangedSubviews: pair)
            row.spacing = 8
            row.alignment = .center
            stack.addArrangedSubview(row)
        }
        compact.addAction(UIAction { [weak self] _ in self?.onCompact?() }, for: .touchUpInside)
        automatic.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Preferences.automaticCompression = automatic.isOn
            refreshSettings()
            onChanged?()
        }, for: .valueChanged)
        threshold.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Preferences.compressionThreshold = Double(threshold.value)
            refreshSettings()
            onChanged?()
        }, for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func refreshSettings() {
        automatic.isOn = Preferences.automaticCompression
        threshold.isEnabled = automatic.isOn
        let fraction = Preferences.compressionThreshold
        if !threshold.isTracking { threshold.value = Float(fraction) }
        percent.text = Preferences.percentText(fraction)
        threshold.accessibilityValue = percent.text
    }

    func update(_ value: ChatContextUsage?, canCompact: Bool, compacting: Bool) {
        refreshSettings()
        if let value, value.window > 0 {
            usage.text = "\(value.tokens.formatted()) / \(value.window.formatted()) (\(Preferences.percentText(value.fraction)))"
            meter.progress = Float(value.fraction)
        } else {
            usage.text = String(localized: "Context Window")
            meter.progress = 0
        }
        compact.setTitle(compacting ? String(localized: "Compressing context") : String(localized: "Compact Now"), for: .normal)
        compact.isEnabled = canCompact && !compacting
        superview?.setNeedsLayout()
    }

    func height(for width: CGFloat) -> CGFloat {
        let size = stack.systemLayoutSizeFitting(CGSize(width: max(1, width - 28), height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        stack.frame = CGRect(x: 14, y: 12, width: size.width, height: ceil(size.height))
        return ceil(size.height) + 24
    }
}
