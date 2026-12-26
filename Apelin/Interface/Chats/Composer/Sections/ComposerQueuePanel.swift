import ApelinProtocol
import UIKit

final class ComposerQueuePanel: ComposerGlassPanel, UITableViewDataSource, UITableViewDelegate {
    var onAction: ((AgentQueueRequest.Action, UUID?, String?, [UUID]?) async throws -> Void)?
    @objc dynamic var presenter: (() -> UIViewController?)?

    private let header = UIControl()
    private let heading = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.down"))
    private let resume = UIButton(type: .system)
    @objc(apelin_queueTable) private dynamic var table = UITableView(frame: .zero, style: .plain)
    @objc private dynamic var chat: UUID?
    @objc private dynamic var running = false
    @objc private dynamic var expanded = false
    @objc private dynamic var pending: UUID?
    private var snapshot = AgentQueueSnapshot()
    // Only a move is optimistic. Keep the host's order until it confirms the move.
    private var rows: [AgentQueueItem] = []

    @objc override dynamic func initializeViews() {
        super.initializeViews()
        isHidden = true
        backgroundColor = .clear
        clipsToBounds = false
        heading.font = .preferredFont(forTextStyle: .subheadline)
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = .secondaryLabel
        heading.textAlignment = .natural
        heading.lineBreakMode = .byTruncatingTail
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit
        chevron.preferredSymbolConfiguration = .init(scale: .small)
        header.isAccessibilityElement = true
        header.accessibilityTraits = .button
        header.addSubview(heading)
        header.addSubview(chevron)
        header.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            expanded.toggle()
            updateHeader()
        }, for: .touchUpInside)
        resume.setImage(UIImage(systemName: "play.fill"), for: .normal)
        resume.accessibilityLabel = String(localized: "Resume Queue")
        resume.addAction(UIAction { [weak self] _ in self?.performAction(.resume) }, for: .touchUpInside)
        addSubview(header)
        addSubview(resume)
        installQueueTable()
    }

    @objc(apelin_installQueueTable) private dynamic func installQueueTable() {
        table.backgroundColor = .clear
        table.separatorInset = .zero
        table.contentInsetAdjustmentBehavior = .never
        table.allowsSelection = false
        table.rowHeight = rowHeight
        table.estimatedRowHeight = 0
        table.register(QueueRow.self, forCellReuseIdentifier: "queue")
        table.dataSource = self
        table.delegate = self
        table.setEditing(true, animated: false)
        addSubview(table)
    }

    func show(_ snapshot: AgentQueueSnapshot, chat: UUID, running: Bool) {
        let switched = self.chat != chat
        guard switched || self.snapshot != snapshot || self.running != running else { return }
        let reset = switched || rows.isEmpty || snapshot.messages.isEmpty
        if switched { pending = nil }
        if reset { expanded = !snapshot.messages.isEmpty }
        let invalidateMoves = rows.count > 1 && (switched || self.snapshot != snapshot)
        if switched || self.snapshot.messages != snapshot.messages { rows = snapshot.messages }
        self.snapshot = snapshot
        self.chat = chat
        self.running = running
        refreshQueueTable(invalidateMoves: invalidateMoves, reset: reset)
        updateHeader()
    }

    @objc(apelin_refreshQueueTable:reset:) private dynamic func refreshQueueTable(invalidateMoves: Bool, reset: Bool) {
        // Editing-mode reordering has no public drag-began callback. Scope the
        // system handle to its snapshot, so old index paths can never be reused.
        let offset = reset ? 0 : table.contentOffset.y
        if invalidateMoves {
            let old = table
            table = UITableView(frame: old.frame, style: .plain)
            old.delegate = nil
            old.dataSource = nil
            old.removeFromSuperview()
            installQueueTable()
        }
        table.reloadData()
        table.contentOffset = CGPoint(x: 0, y: min(max(0, offset), max(0, CGFloat(rows.count) * rowHeight - bodyHeight)))
    }

    @objc(apelin_queueRowHeight) private dynamic var rowHeight: CGFloat {
        max(44, UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection).lineHeight + 16)
    }

    @objc(apelin_queueHeaderHeight) private dynamic var headerHeight: CGFloat {
        max(heading.font.lineHeight, chevron.intrinsicContentSize.height) + 8
    }

    @objc(apelin_queueBodyHeight) private dynamic var bodyHeight: CGFloat {
        expanded ? min(160, CGFloat(rows.count) * rowHeight) : 0
    }

    @objc(apelin_updateQueueHeader) private dynamic func updateHeader() {
        isHidden = rows.isEmpty
        table.isHidden = !expanded
        table.rowHeight = rowHeight
        resume.isHidden = !snapshot.paused
        resume.isEnabled = pending == nil
        guard !rows.isEmpty else { preferredHeight = 0; return }
        heading.text = String(localized: "\(rows.count) Messages Waiting")
        header.accessibilityLabel = heading.text
        header.accessibilityValue = snapshot.paused ? String(localized: "Paused")
            : (expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        preferredHeight = headerHeight + 16 + bodyHeight
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateHeader()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = ComposerMetrics.Spacing.md
        let y = ComposerMetrics.Spacing.sm
        let width = max(0, bounds.width - x * 2)
        let h = headerHeight
        let playWidth: CGFloat = resume.isHidden ? 0 : 44
        let headerWidth = max(0, width - playWidth)
        resume.frame = directionalFrame(CGRect(x: bounds.width - x - 44, y: 0, width: 44, height: h + 16))
        header.frame = directionalFrame(CGRect(x: x, y: y, width: headerWidth, height: h))
        let arrow = chevron.intrinsicContentSize
        let titleHeight = heading.font.lineHeight
        heading.frame = header.directionalFrame(CGRect(x: 0, y: (h - titleHeight) / 2,
            width: max(0, headerWidth - arrow.width - 8), height: titleHeight))
        chevron.bounds.size = arrow
        chevron.center = CGPoint(x: laysOutRightToLeft ? arrow.width / 2 : headerWidth - arrow.width / 2, y: h / 2)
        chevron.transform = CGAffineTransform(rotationAngle: expanded ? 0 : directionalOffset(-.pi / 2))
        table.frame = CGRect(x: x, y: y + h, width: width, height: bodyHeight)
    }

    @objc dynamic func tableView(_ tableView: UITableView, numberOfRowsInSection _: Int) -> Int {
        tableView === table ? rows.count : 0
    }

    @objc dynamic func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "queue", for: path)
        guard tableView === table, rows.indices.contains(path.row), let row = cell as? QueueRow else { return cell }
        let item = rows[path.row]
        row.configure(item, index: path.row, count: rows.count, running: running)
        row.act = { [weak self, weak tableView, id = item.id] action in
            guard let self, tableView === table else { return }
            performAction(action, id: id)
        }
        row.move = { [weak self, weak tableView, id = item.id] offset in
            guard let self, let tableView, tableView === table,
                  let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            return moveRow(from: index, to: index + offset)
        }
        return cell
    }

    @objc dynamic func tableView(_ tableView: UITableView, canMoveRowAt _: IndexPath) -> Bool {
        tableView === table && rows.count > 1
    }

    @objc dynamic func tableView(_: UITableView, editingStyleForRowAt _: IndexPath) -> UITableViewCell.EditingStyle { .none }

    @objc dynamic func tableView(_: UITableView, shouldIndentWhileEditingRowAt _: IndexPath) -> Bool { false }

    @objc dynamic func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        guard tableView === table else { return }
        _ = moveRow(from: source.row, to: destination.row)
    }

    @objc(apelin_moveQueueRow:to:) private dynamic func moveRow(from source: Int, to destination: Int) -> Bool {
        // Let UIKit finish the move before updating the numbers or undoing a rejected move.
        DispatchQueue.main.async { [weak table = self.table] in table?.reloadData() }
        guard source != destination, pending == nil, onAction != nil, chat != nil,
              rows.indices.contains(source), rows.indices.contains(destination) else { return false }
        let item = rows.remove(at: source)
        rows.insert(item, at: destination)
        performAction(.reorder, order: rows.map(\.id))
        return true
    }

    private func performAction(_ action: AgentQueueRequest.Action, id: UUID? = nil, order: [UUID]? = nil) {
        guard pending == nil, let onAction, let chat else { return }
        if action == .steer, !running { return }
        if action == .resume, !snapshot.paused { return }
        if let id, !rows.contains(where: { $0.id == id && (!$0.editing || action == .hold) }) { return }
        let host = presenter?() ?? hostingViewController
        if action == .hold, host?.viewIfLoaded?.window == nil || host?.presentedViewController != nil { return }
        let token = UUID()
        pending = token
        resume.isEnabled = false
        // This controller is reused across chats. Never look up a new action
        // after awaiting hold, even if the sheet outlives its original panel.
        Task { [weak self, weak host] in
            defer {
                if self?.pending == token {
                    self?.pending = nil
                    self?.resume.isEnabled = true
                }
            }
            do {
                try await onAction(action, id, nil, order)
                guard action == .hold, let id else { return }
                guard let self, self.pending == token, self.chat == chat, self.window != nil,
                      let host, host.viewIfLoaded?.window != nil, !host.isBeingDismissed,
                      host.presentedViewController == nil,
                      let item = self.rows.first(where: { $0.id == id }) else {
                    try await onAction(.resume, id, nil, nil)
                    return
                }
                let editor = EditMessageSheet(text: item.text, hasAttachments: !item.attachments.isEmpty) { text in
                    try await onAction(.edit, id, text, nil)
                } onCancel: { [weak self, weak host] in
                    Task {
                        do { try await onAction(.resume, id, nil, nil) }
                        catch {
                            if self?.chat == chat { host?.presentNotice(title: "Unable to Update Queue", message: error.readableMessage) }
                        }
                    }
                }
                editor.presentEditor(from: host)
            } catch {
                guard let self, pending == token else { return }
                if action == .reorder {
                    rows = snapshot.messages
                    refreshQueueTable(invalidateMoves: true, reset: false)
                    updateHeader()
                }
                host?.presentNotice(title: "Unable to Update Queue", message: error.readableMessage)
            }
        }
    }
}

@MainActor private func queueButton(_ symbol: String, _ name: String) -> UIButton {
    let button = UIButton(type: .system)
    button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
    button.accessibilityLabel = name
    return button
}

private final class QueueRow: UITableViewCell {
    private let preview = UILabel()
    private let steer = queueButton("arrow.up.to.line", String(localized: "Steer Current Run"))
    private let edit = queueButton("pencil", String(localized: "Edit Message"))
    private let remove = queueButton("trash", String(localized: "Delete Message"))
    var act: ((AgentQueueRequest.Action) -> Void)?
    @objc(apelin_queueMove) dynamic var move: ((Int) -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        showsReorderControl = true
        isAccessibilityElement = false
        preview.font = .preferredFont(forTextStyle: .footnote)
        preview.adjustsFontForContentSizeCategory = true
        preview.textColor = .secondaryLabel
        preview.numberOfLines = 1
        preview.lineBreakMode = .byTruncatingTail
        remove.tintColor = .systemRed
        steer.addAction(UIAction { [weak self] _ in self?.act?(.steer) }, for: .touchUpInside)
        edit.addAction(UIAction { [weak self] _ in self?.act?(.hold) }, for: .touchUpInside)
        remove.addAction(UIAction { [weak self] _ in self?.act?(.delete) }, for: .touchUpInside)
        for view in [preview, steer, edit, remove] as [UIView] { contentView.addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func configure(_ item: AgentQueueItem, index: Int, count: Int, running: Bool) {
        let text = item.text.prefix(180).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let source = ChatTranscript.sourceLine(item.source) ?? ""
        let files = item.attachments.map { attachment in
            let name = attachment.name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return name.isEmpty ? String(localized: "Attachment") : name
        }
        let attachments = files.isEmpty ? "" : "📎 " + files.joined(separator: ", ")
        let summary = [source, text, attachments].filter { !$0.isEmpty }.joined(separator: " ")
        preview.text = "\(index + 1). \(summary)"
        steer.isEnabled = running && !item.editing
        // The original editor may have disconnected before releasing its hold.
        // Reopening that same item is safe; the host rejects a different hold.
        edit.isEnabled = true
        remove.isEnabled = !item.editing
        for button in [steer, edit, remove] { button.accessibilityValue = preview.text }
        var actions: [UIAccessibilityCustomAction] = []
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Up")) { [weak self] _ in self?.move?(-1) ?? false })
        }
        if index + 1 < count {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Down")) { [weak self] _ in self?.move?(1) ?? false })
        }
        preview.accessibilityCustomActions = actions
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = contentView.bounds.height
        let width = max(0, contentView.bounds.width - 132)
        preview.frame = contentView.directionalFrame(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, button) in [steer, edit, remove].enumerated() {
            button.frame = contentView.directionalFrame(CGRect(x: width + CGFloat(index) * 44, y: 0, width: 44, height: height))
        }
    }
}
