import UIKit

final class ComposerCompressionController: FormTableController {
    private let usage: ChatContextUsage?
    private let canCompact: Bool
    private let compacting: Bool
    private let meter = ContextMeter(style: .default, reuseIdentifier: nil)
    var onChanged: (() -> Void)?
    var onCompact: (() -> Void)?

    init(usage: ChatContextUsage?, canCompact: Bool, compacting: Bool) {
        self.usage = usage
        self.canCompact = canCompact
        self.compacting = compacting
        super.init()
        title = String(localized: "Automatic Compaction")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("Use init(usage:canCompact:compacting:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(CompressionSliderCell.self, forCellReuseIdentifier: "slider")
        updateRows()
    }

    private func updateRows() {
        let enabled = Preferences.automaticCompression
        let current = Preferences.compressionThreshold
        let title = String(localized: "Compression Trigger Threshold")
        var rows: [FormRow] = []
        if let usage, usage.window > 0 {
            rows.append(.value("usage", title: String(localized: "Context Window"),
                               detail: "\(usage.tokens.formatted()) / \(usage.window.formatted()) (\(Preferences.percentText(usage.fraction)))", style: .subtitle))
            meter.fraction = CGFloat(usage.fraction)
            meter.threshold = enabled ? CGFloat(current) : nil
            meter.setNeedsDisplay()
            rows.append(.view("meter", cell: meter))
        }
        rows.append(.action("compress.now", title: compacting ? String(localized: "Compressing context") : String(localized: "Compact Now"), enabled: canCompact && !compacting) { [weak self] in
            guard let self else { return }
            dismiss(animated: true) { self.onCompact?() }
        })
        apply([
            FormSection("now", header: String(localized: "This Conversation"), rows: rows),
            FormSection("automatic", footer: String(localized: "Context compaction starts when usage reaches this percentage, adjustable from 0 to 100%."), rows: [
                .toggle("automatic.enabled", title: String(localized: "Automatic Compaction"), isOn: enabled) { [weak self] isOn in
                    Preferences.automaticCompression = isOn
                    self?.updateRows()
                    self?.onChanged?()
                },
                .value("threshold", title: title, detail: Preferences.percentText(current)),
                .custom("threshold.slider", reuseID: "slider", tag: enabled) { [weak self] cell in
                    (cell as? CompressionSliderCell)?.configure(title: title, range: Preferences.compressionThresholdRange, fraction: current, enabled: enabled) { [weak self] value in
                        Preferences.compressionThreshold = value
                        self?.updateRows()
                        self?.onChanged?()
                    }
                },
            ]),
        ], animatingDifferences: false)
    }
}

private final class ContextMeter: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        isAccessibilityElement = false
        contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    var fraction: CGFloat = 0
    var threshold: CGFloat?

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        let bar = CGRect(x: 16, y: bounds.midY - 4, width: max(0, bounds.width - 32), height: 8)
        UIColor.systemGray5.setFill()
        UIRectFill(bar)
        UIColor.systemBlue.setFill()
        UIRectFill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * fraction, height: bar.height))
        if let threshold {
            UIColor.label.setFill()
            UIRectFill(CGRect(x: bar.minX + bar.width * threshold - 1, y: bar.minY - 3, width: 2, height: 14))
        }
    }
}
