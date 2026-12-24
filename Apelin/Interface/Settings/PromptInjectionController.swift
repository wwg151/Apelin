import UIKit

/// Settings ▸ Agent ▸ Prompt Injection: the switch, and the text every
/// conversation carries before the rest of its prompt — a chat already open
/// hears it in its next message, since a session's prompt is the snapshot it
/// opened with. Both save as they change — there is nothing to confirm, and a
/// page that asked for a Save button would keep a half-typed prompt out of the
/// next chat.
final class PromptInjectionController: FormTableController, UITextViewDelegate {
    private lazy var textView = PlaceholderTextView(
        placeholder: String(localized: "What should every conversation be told first?"),
        accessibilityLabel: String(localized: "Injected Prompt"),
    )
    @objc private dynamic lazy var textCell: UITableViewCell = .formField(textView, minHeight: 220)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Prompt Injection")
        navigationItem.backButtonDisplayMode = .minimal
        tableView.keyboardDismissMode = .interactive
        tableView.selfSizingInvalidation = .enabledIncludingConstraints
        textView.text = Preferences.PromptInjection.text
        textView.delegate = self
        updateRows()
        textView.updatePlaceholder()
    }

    @objc private dynamic func updateRows() {
        apply([
            FormSection(
                "injection",
                footer: String(localized: """
                This text goes at the top of the system prompt, before everything else, for every conversation; one \
                that is already open hears it in its next message. The switch turns it off without losing what you wrote.
                """),
                rows: [
                    .toggle("enabled", title: String(localized: "Enabled"), systemImage: "text.quote", isOn: Preferences.PromptInjection.enabled) { [weak self] on in
                        Preferences.PromptInjection.enabled = on
                        self?.updateRows()
                    },
                    .view("text", cell: textCell),
                ],
            ),
        ])
    }

    @objc dynamic func textViewDidChange(_: UITextView) {
        Preferences.PromptInjection.text = textView.text
        textView.updatePlaceholder()
        // The cell's height follows the text it holds.
        tableView.beginUpdates()
        tableView.endUpdates()
    }
}
