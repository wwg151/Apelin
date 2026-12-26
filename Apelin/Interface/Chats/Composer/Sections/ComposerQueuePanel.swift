import UIKit

final class ComposerQueuePanel: ComposerGlassPanel {
    private struct Entry: Equatable {
        let id: UUID
        let preview: String
        let canWithdraw: Bool
    }

    private let header = UIButton(type: .system)
    private let scroll = UIScrollView()
    private var chat: UUID?
    private var entries: [Entry] = []
    private var expanded = false
    private var rows: [UIView] = []
    var onWithdraw: ((UUID) -> Void)?

    override func initializeViews() {
        super.initializeViews()
        addSubview(header)
        addSubview(scroll)
        header.contentHorizontalAlignment = .leading
        header.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        header.titleLabel?.lineBreakMode = .byTruncatingTail
        header.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            expanded.toggle()
            updateHeader()
        }, for: .touchUpInside)
    }

    func show(_ transcript: ChatTranscript, chat: UUID) {
        let next = transcript.messages.compactMap { message -> Entry? in
            guard message.isQueued else { return nil }
            let text = message.text.prefix(180).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let preview = text.isEmpty ? (message.attachments.first?.name ?? String(localized: "Attachment")) : text
            return Entry(id: message.id, preview: preview, canWithdraw: transcript.canWithdraw(message.id))
        }
        guard self.chat != chat || next != entries else { return }
        if self.chat != chat || next.isEmpty {
            expanded = false
            scroll.contentOffset = .zero
        }
        self.chat = chat
        entries = next
        rows.forEach { $0.removeFromSuperview() }
        rows = next.enumerated().map { index, entry in
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .footnote)
            label.text = "\(index + 1).  \(entry.preview)"
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "arrow.uturn.backward.circle"), for: .normal)
            button.accessibilityLabel = String(localized: "Return to Draft")
            button.accessibilityValue = label.text
            button.isEnabled = entry.canWithdraw
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.onWithdraw?(entry.id) }, for: .touchUpInside)
            let row = UIStackView(arrangedSubviews: [label, button])
            scroll.addSubview(row)
            return row
        }
        updateHeader()
    }

    private func updateHeader() {
        scroll.isHidden = !expanded
        guard let first = entries.first else { preferredHeight = 0; return }
        let title = String(localized: "Waiting to Send") + " (\(entries.count))"
        header.setImage(UIImage(systemName: expanded ? "chevron.up" : "chevron.down"), for: .normal)
        header.setTitle("  " + title + (expanded ? "" : "   " + first.preview), for: .normal)
        header.accessibilityValue = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
        preferredHeight = 44 + (expanded ? CGFloat(min(entries.count, 3)) * 44 : 0)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        header.frame = CGRect(x: 12, y: 0, width: max(0, bounds.width - 24), height: 44)
        scroll.frame = CGRect(x: 10, y: 44, width: max(0, bounds.width - 20), height: max(0, bounds.height - 44))
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * 44, width: scroll.bounds.width, height: 44)
        }
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: CGFloat(rows.count) * 44)
    }
}
