import UIKit

/// Settings ▸ Preferences: the app's own choices, with inline context
/// controls. The sections, wording and ranges are Luros'.
final class PreferencesController: FormTableController {
    private static let sliderReuseID = "compression-slider"
    private static let thresholdRow = "compression.threshold"
    private static let thresholdSliderRow = "compression.thresholdSlider"
    private static let retentionRow = "compression.retention"
    private static let retentionSliderRow = "compression.retentionSlider"

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Preferences")
        navigationItem.backButtonDisplayMode = .minimal
        tableView.register(CompressionSliderCell.self, forCellReuseIdentifier: Self.sliderReuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        updateRows()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRows()
    }

    private func updateRows() {
        let enabled = Preferences.automaticCompression
        apply([
            FormSection(
                "context",
                header: String(localized: "Context Management"),
                footer: String(localized: "Context compaction starts when usage reaches this percentage, adjustable from 0 to 100%."),
                rows: [
                    .value("compression.automatic", title: String(localized: "Automatic Compaction"), toggle: enabled, onToggle: { [weak self] isOn in
                        Preferences.automaticCompression = isOn
                        self?.updateRows()
                    }),
                    .value(
                        Self.thresholdRow,
                        title: String(localized: "Compression Trigger Threshold"),
                        detail: Preferences.percentText(Preferences.compressionThreshold),
                    ),
                    .custom(
                        Self.thresholdSliderRow, reuseID: Self.sliderReuseID, tag: enabled,
                    ) { [weak self] cell in
                        guard let self, let cell = cell as? CompressionSliderCell else { return }
                        cell.configure(
                            title: String(localized: "Compression Trigger Threshold"),
                            range: Preferences.compressionThresholdRange,
                            fraction: Preferences.compressionThreshold,
                            enabled: Preferences.automaticCompression,
                        ) { [weak self] fraction in
                            Preferences.compressionThreshold = fraction
                            self?.updateRows()
                        }
                    },
                ],
            ),
            FormSection(
                "retention",
                footer: String(localized: "How much recent conversation to keep verbatim after compaction. Higher values keep more, adjustable from 10% to 80%."),
                rows: [
                    .value(
                        Self.retentionRow,
                        title: String(localized: "Compression Retention Ratio"),
                        detail: Preferences.percentText(Preferences.compressionRetention),
                    ),
                    .custom(
                        Self.retentionSliderRow, reuseID: Self.sliderReuseID, tag: true,
                    ) { cell in
                        guard let cell = cell as? CompressionSliderCell else { return }
                        cell.configure(
                            title: String(localized: "Compression Retention Ratio"),
                            range: Preferences.compressionRetentionRange,
                            fraction: Preferences.compressionRetention,
                            enabled: true,
                        ) { [weak self] fraction in
                            Preferences.compressionRetention = fraction
                            self?.updateRows()
                        }
                    },
                ],
            ),
        ])
    }
}

private final class CompressionSliderCell: UITableViewCell {
    private let slider = CompressionSlider()
    private var onChange: ((Double) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        slider.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(slider)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            slider.topAnchor.constraint(equalTo: margins.topAnchor),
            slider.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
        ])
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func configure(title: String, range: ClosedRange<Double>, fraction: Double, enabled: Bool,
                   onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        slider.minimumValue = Float(range.lowerBound * 20)
        slider.maximumValue = Float(range.upperBound * 20)
        slider.value = Float(fraction * 20)
        slider.isEnabled = enabled
        slider.accessibilityLabel = title
        slider.accessibilityValue = Preferences.percentText(fraction)
    }

    @objc dynamic private func sliderChanged() {
        slider.value = slider.value.rounded()
        let fraction = Double(slider.value) / 20
        slider.accessibilityValue = Preferences.percentText(fraction)
        onChange?(fraction)
    }
}

private final class CompressionSlider: UISlider {
    override func accessibilityIncrement() { adjust(by: 1) }
    override func accessibilityDecrement() { adjust(by: -1) }

    @objc(apelin_adjustCompressionSliderBy:) dynamic private func adjust(by step: Float) {
        guard isEnabled else { return }
        value = min(max(value + step, minimumValue), maximumValue)
        sendActions(for: .valueChanged)
    }
}
