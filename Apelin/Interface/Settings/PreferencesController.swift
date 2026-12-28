import UIKit

/// Settings ▸ Preferences: the app's own choices, with inline context
/// controls. The sections, wording and ranges are Luros'.
final class PreferencesController: FormTableController {
    private static let sliderReuseID = "compression-slider"
    private static let attachmentLimitRow = "chat.attachmentLimit"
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

    private func updateRows(changedIDs: Set<String> = []) {
        let enabled = Preferences.automaticCompression
        apply([
            FormSection(
                "app",
                footer: String(localized: "The interface changes the next time Apelin starts."),
                rows: [
                    .value(
                        "language",
                        title: String(localized: "Language"),
                        detail: Preferences.Language.summary,
                        systemImage: "globe",
                        accessory: .disclosureIndicator,
                        onSelect: { [weak self] in self?.chooseLanguage() },
                    ),
                ],
            ),
            FormSection(
                "chat",
                header: String(localized: "Chat"),
                rows: [
                    .value(
                        "launch",
                        title: String(localized: "On Launch"),
                        detail: Preferences.launch.title,
                        systemImage: "power",
                        accessory: .disclosureIndicator,
                        onSelect: { [weak self] in self?.chooseLaunch() },
                    ),
                    .value(
                        "returnKey",
                        title: String(localized: "Return Key"),
                        detail: ComposerBehavior.useConfirmationOnSend ? String(localized: "New Line") : String(localized: "Send"),
                        systemImage: "return",
                        accessory: .disclosureIndicator,
                        onSelect: { [weak self] in self?.chooseReturnKey() },
                    ),
                    .value(
                        Self.attachmentLimitRow,
                        title: String(localized: "Attachment Size Limit"),
                        detail: ComposerBehavior.attachmentLimitEnabled
                            ? String(localized: "Up to \(ComposerBehavior.attachmentLimitMB) MB per file")
                            : String(localized: "32 MB per file (default)"),
                        style: .subtitle, systemImage: "paperclip",
                        toggle: ComposerBehavior.attachmentLimitEnabled,
                        onToggle: { [weak self] isOn in
                            if isOn {
                                self?.chooseAttachmentLimit()
                            } else {
                                ComposerBehavior.attachmentLimitEnabled = false
                                self?.updateRows()
                            }
                        },
                        onSelect: { [weak self] in self?.chooseAttachmentLimit() },
                    ),
                ],
            ),
            FormSection(
                "context",
                header: String(localized: "Context Management"),
                footer: String(localized: "Context compaction starts when usage reaches this percentage, adjustable from 0 to 100%."),
                rows: [
                    .value("compression.automatic", title: String(localized: "Automatic Compaction"), systemImage: "arrow.down.right.and.arrow.up.left", toggle: enabled, onToggle: { [weak self] isOn in
                        Preferences.automaticCompression = isOn
                        self?.updateRows()
                    }),
                    .value(
                        Self.thresholdRow,
                        title: String(localized: "Compression Trigger Threshold"),
                        detail: Preferences.percentText(Preferences.compressionThreshold),
                        systemImage: "gauge",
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
                        systemImage: "chart.pie",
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
        ], changedIDs: changedIDs)
    }

    private func chooseLanguage() {
        let choices = Preferences.Language.choices
        let selected = Preferences.Language.chosen
            .flatMap { code in choices.firstIndex { $0.code == code } }
            .map { $0 + 1 } ?? 0
        navigationController?.pushViewController(
            SettingChoiceController(
                title: String(localized: "Language"),
                options: [String(localized: "Follow System")] + choices.map { $0.title },
                selected: selected,
            ) { [weak self] index in
                let code = index == 0 ? nil : choices[index - 1].code
                // Read before the choice lands: following the system changes
                // nothing while the app already follows it.
                let changes = Preferences.Language.changes(code)
                Preferences.Language.choose(code)
                if changes { self?.offerRestart() }
            },
            animated: true,
        )
    }

    private func chooseLaunch() {
        let launches = Preferences.Launch.allCases
        navigationController?.pushViewController(
            SettingChoiceController(
                title: String(localized: "On Launch"),
                options: launches.map(\.title),
                selected: launches.firstIndex(of: Preferences.launch) ?? 0,
            ) { index in
                Preferences.launch = launches[index]
            },
            animated: true,
        )
    }

    private func chooseAttachmentLimit() {
        let instruction = String(localized: "Enter a whole number from 1 to 300 MB.")
        let alert = UIAlertController(title: String(localized: "Attachment Size Limit"), message: instruction, preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.text = String(ComposerBehavior.attachmentLimitMB)
            field.accessibilityLabel = String(localized: "Maximum attachment size in megabytes")
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
            self?.updateRows(changedIDs: [Self.attachmentLimitRow])
        })
        alert.addAction(UIAlertAction(title: String(localized: "Use Default"), style: .default) { [weak self] _ in
            ComposerBehavior.attachmentLimitEnabled = false
            self?.updateRows(changedIDs: [Self.attachmentLimitRow])
        })
        alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self, weak alert] _ in
            guard let raw = alert?.textFields?.first?.text, let megabytes = Int(raw), ComposerBehavior.attachmentRangeMB.contains(megabytes) else {
                self?.updateRows(changedIDs: [Self.attachmentLimitRow])
                self?.presentNotice(title: "Invalid Attachment Size", message: instruction)
                return
            }
            ComposerBehavior.attachmentLimitMB = megabytes
            ComposerBehavior.attachmentLimitEnabled = true
            self?.updateRows()
        })
        present(alert, animated: true)
    }

    private func chooseReturnKey() {
        navigationController?.pushViewController(
            SettingChoiceController(
                title: String(localized: "Return Key"),
                options: [String(localized: "Send"), String(localized: "New Line")],
                selected: ComposerBehavior.useConfirmationOnSend ? 1 : 0,
            ) { index in ComposerBehavior.useConfirmationOnSend = index == 1 },
            animated: true,
        )
    }

    /// A bundle settles its language when it starts, so the choice is kept
    /// for the next launch: say so, and offer to leave now to see it.
    private func offerRestart() {
        let alert = UIAlertController(
            title: String(localized: "Language"),
            message: String(localized: "The interface changes the next time Apelin starts."),
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Quit"), style: .destructive) { _ in
            QuietExit.run()
        })
        // The page that took the tap is on top of the same stack; presenting
        // from it would be presenting from a view that is not on screen.
        (navigationController ?? self).present(alert, animated: true)
    }
}

final class CompressionSliderCell: UITableViewCell {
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
