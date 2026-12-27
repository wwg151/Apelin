import ApelinProtocol
import UIKit

final class ComposerReviewSection: ComposerSectionView {
    var onDraftChanged: ((WorkflowReviewDraft) -> Void)?
    var onRepair: ((WorkflowReviewDraft) -> Void)?
    var onAccept: (() -> Void)?
    private var status: WorkflowStatus?
    private var draft: WorkflowReviewDraft?
    private let title = UILabel()
    private let scroll = UIScrollView()
    private var rows: [ComposerChoiceRow] = []
    private let notes = UITextView()
    private let repairButton = UIButton(type: .system)
    private let acceptButton = UIButton(type: .system)

    override func initializeViews() {
        super.initializeViews()
        title.text = String(localized: "Review Findings")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits.insert(.header)
        notes.font = .preferredFont(forTextStyle: .body)
        notes.adjustsFontForContentSizeCategory = true
        notes.backgroundColor = .tertiarySystemFill
        notes.layer.cornerRadius = 9
        notes.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        notes.accessibilityLabel = String(localized: "Additional Notes")
        notes.delegate = self
        var repair = UIButton.Configuration.filled()
        repair.title = String(localized: "Fix Selected Issues")
        repair.cornerStyle = .medium
        repairButton.configuration = repair
        var accept = UIButton.Configuration.gray()
        accept.title = String(localized: "Accept and Finish")
        accept.cornerStyle = .medium
        acceptButton.configuration = accept
        repairButton.addAction(UIAction { [weak self] _ in
            guard let self, let draft = self.draft else { return }
            self.onRepair?(draft)
        }, for: .touchUpInside)
        acceptButton.addAction(UIAction { [weak self] _ in self?.onAccept?() }, for: .touchUpInside)
        [title, scroll, notes, repairButton, acceptButton].forEach(addSubview)
        alpha = 0
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    func setWidth(_ width: CGFloat) {
        guard width > 0, bounds.width != width else { return }
        bounds.size.width = width
        if status != nil { preferredHeight = measure() }
    }

    func show(_ status: WorkflowStatus?, draft: WorkflowReviewDraft?) {
        guard self.status?.revision != status?.revision || self.draft != draft || (status == nil) != (self.status == nil) else { return }
        let visible = status?.phase == "decision" && draft != nil
        self.status = visible ? status : nil
        self.draft = visible ? draft : nil
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        if let status = self.status, let saved = self.draft {
            for index in status.issues.indices {
                let row = ComposerChoiceRow(title: status.issues[index], detail: nil, icon: nil,
                                            chosen: saved.selected.contains(index), style: .multipleChoice)
                row.addAction(UIAction { [weak self, weak row] _ in
                    guard let self, let row, var current = self.draft else { return }
                    if !current.selected.insert(index).inserted { current.selected.remove(index) }
                    self.draft = current
                    row.setChosen(current.selected.contains(index))
                    self.repairButton.isEnabled = !(current.repairText(for: self.status?.issues ?? []).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    self.onDraftChanged?(current)
                    self.preferredHeight = self.measure()
                }, for: .touchUpInside)
                rows.append(row)
                scroll.addSubview(row)
            }
            notes.text = saved.notes
            notes.isEditable = true
            repairButton.isEnabled = !saved.repairText(for: status.issues).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            saved.selected.formIntersection(status.issues.indices)
        } else {
            notes.text = ""
            notes.isEditable = false
        }
        let show = self.status != nil
        performAnimated { [self] in
            alpha = show ? 1 : 0
            isUserInteractionEnabled = show
            accessibilityElementsHidden = !show
            preferredHeight = show ? measure() : 0
            superview?.setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard status != nil else { return }
        preferredHeight = measure()
    }

    private func measure() -> CGFloat {
        let width = bounds.width
        guard width > 0, status != nil else { return 0 }
        let gap = ChatMarkdownView.blockSpacing
        title.frame = CGRect(x: 0, y: gap, width: width, height: ceil(title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
        var rowY: CGFloat = 0
        for row in rows {
            let h = ceil(row.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            row.frame = CGRect(x: 0, y: rowY, width: width, height: h)
            rowY = row.frame.maxY + 7
        }
        let rowContentHeight = max(0, rowY - (rows.isEmpty ? 0 : 7))
        let issueHeight = min(rowContentHeight, 180)
        scroll.frame = CGRect(x: 0, y: title.frame.maxY + gap, width: width, height: issueHeight)
        scroll.contentSize = CGSize(width: width, height: rowContentHeight)
        var y = scroll.frame.maxY + gap
        let noteHeight = max(72, ceil(notes.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
        notes.frame = CGRect(x: 0, y: y, width: width, height: noteHeight)
        y = notes.frame.maxY + gap
        let buttonH: CGFloat = 44
        let buttonW = (width - gap) / 2
        let line = CGRect(x: 0, y: y, width: width, height: buttonH)
        repairButton.frame = directionalFrame(CGRect(x: 0, y: y, width: buttonW, height: buttonH), across: line)
        acceptButton.frame = directionalFrame(CGRect(x: buttonW + gap, y: y, width: buttonW, height: buttonH), across: line)
        return acceptButton.frame.maxY + gap
    }
}

extension ComposerReviewSection: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        guard var current = draft else { return }
        current.notes = textView.text
        draft = current
        repairButton.isEnabled = !(status.map { current.repairText(for: $0.issues) } ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        onDraftChanged?(current)
        preferredHeight = measure()
    }
}
