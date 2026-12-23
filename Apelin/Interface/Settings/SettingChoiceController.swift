import UIKit

/// A handful of answers with the one in use ticked. The page stays open after
/// a tap, as Permission Mode does, so the reader sees what they picked before
/// going back. Ported from Luros.
final class SettingChoiceController: FormTableController {
    private let titles: [String]
    private let choose: (Int) -> Void
    private var selected: Int

    init(title: String, options: [String], selected: Int, choose: @escaping (Int) -> Void) {
        titles = options
        self.selected = selected
        self.choose = choose
        super.init()
        self.title = title
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.backButtonDisplayMode = .minimal
        updateRows()
    }

    private func updateRows() {
        apply([FormSection("options", rows: titles.enumerated().map { index, title in
            .checkmark("option.\(index)", title: title, selected: index == selected) { [weak self] in
                guard let self, index != selected else { return }
                selected = index
                choose(index)
                updateRows()
            }
        })])
    }
}
