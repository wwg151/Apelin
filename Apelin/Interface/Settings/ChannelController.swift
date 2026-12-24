import ApelinCore
import ApelinProtocol
import CoreImage.CIFilterBuiltins
import UIKit

/// Settings ▸ Other ▸ ClawBot: both channels' connections and conversation settings.
/// The host polls sign-ins and saves each channel's settings as they change.
final class ChannelController: FormTableController {
    private enum Section: Hashable, CaseIterable {
        case weChat
        case qq
        case commands

        var kind: ChannelKind? {
            switch self {
            case .weChat: .weChatClawBot
            case .qq: .qqClawBot
            case .commands: nil
            }
        }
    }

    private enum Row: Hashable {
        case status
        case enabled
        case scan
        case code
        case signIn
        case manualSignIn
        case pair
        case qqUnpairedDMs
        case qqOpenID
        case signOut
        case project
        case approvalMode
        case commands
    }

    private static let selectedChannelKey = "clawBot.selectedChannel"
    private var selectedSection: Section = .weChat
    private lazy var channelPicker: UISegmentedControl = {
        let control = UISegmentedControl(items: [
            String(localized: "WeChat CLAWBOT"),
            String(localized: "QQ CLAWBOT"),
        ])
        control.selectedSegmentIndex = 0
        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            selectChannel(channelPicker.selectedSegmentIndex == 1 ? .qq : .weChat)
        }, for: .valueChanged)
        return control
    }()

    private func selectChannel(_ section: Section) {
        guard section != selectedSection else { return }
        selectedSection = section
        UserDefaults.standard.set(section == .qq ? "qq" : "weChat", forKey: Self.selectedChannelKey)
        tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: -tableView.adjustedContentInset.top), animated: false)
        pinChannelPicker()
        guard !UIAccessibility.isReduceMotionEnabled else {
            updateRows(animatingDifferences: false)
            return
        }
        UIView.transition(with: tableView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { [weak self] in
            self?.updateRows(animatingDifferences: false)
        }
    }

    /// The picker stays at the top while the settings below scroll under it.
    private func pinChannelPicker() {
        guard let header = tableView.tableHeaderView else { return }
        if tableView.bounds.width > 0, abs(header.frame.width - tableView.bounds.width) > 0.5 {
            var frame = header.frame
            frame.size.width = tableView.bounds.width
            header.frame = frame
        }
        let y = tableView.contentOffset.y + tableView.adjustedContentInset.top
        if header.frame.origin.y != y {
            var frame = header.frame
            frame.origin.y = y
            header.frame = frame
        }
        tableView.bringSubviewToFront(header)
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        pinChannelPicker()
    }

    private var states: [ChannelKind: ChannelState] = [:]
    private var changing: Set<ChannelKind> = []
    private var changeRevisions: [ChannelKind: Int] = [:]
    private var polls: [Task<Void, Never>] = []

    private func qrTitle(for kind: ChannelKind) -> String {
        kind == .qqClawBot ? String(localized: "QQ sign-in code") : String(localized: "WeChat sign-in code")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "ClawBot")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.backButtonDisplayMode = .minimal
        let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 52))
        header.backgroundColor = .systemGroupedBackground
        let margins = header.layoutMarginsGuide
        channelPicker.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(channelPicker)
        NSLayoutConstraint.activate([
            channelPicker.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            channelPicker.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            channelPicker.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        tableView.tableHeaderView = header
        tableView.bringSubviewToFront(header)
        if UserDefaults.standard.string(forKey: Self.selectedChannelKey) == "qq" {
            selectedSection = .qq
            channelPicker.selectedSegmentIndex = 1
        }
        updateRows()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        tableView.tableHeaderView?.directionalLayoutMargins = tableView.directionalLayoutMargins
        pinChannelPicker()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startPolling()
        // The page is where the channel is configured: what Settings ▸ Models
        // holds goes with it, so `/model` in WeChat lists the app's models,
        // and the app's own language goes with it too, so a reply reads the
        // way this page does.
        Task {
            await WeChatModelList.pushIfChanged()
            await ChannelLanguage.pushWeChatIfChanged()
        }
        Task {
            guard let status = try? await ApelinService.app.channelStatus(kind: .qqClawBot), status.kind == .qqClawBot else { return }
            _ = try? await ApelinService.app.channelConfigure(language: ChannelLanguage.current, kind: .qqClawBot)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPolling()
    }

    // MARK: Reading the channel

    private func startPolling() {
        stopPolling()
        polls = Section.allCases.compactMap(\.kind).map { kind in
            Task { [weak self] in
                while !Task.isCancelled, self != nil {
                    await self?.load(kind)
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
                }
            }
        }
    }

    private func stopPolling() {
        for poll in polls { poll.cancel() }
        polls.removeAll()
    }

    private func load(_ kind: ChannelKind) async {
        guard !changing.contains(kind) else { return }
        let revision = changeRevisions[kind]
        guard let state = try? await ApelinService.app.channelStatus(kind: kind),
              !Task.isCancelled, changeRevisions[kind] == revision else { return }
        apply(state, for: kind)
    }

    private func apply(_ state: ChannelState, for kind: ChannelKind) {
        guard state.kind == kind, state != states[kind] else { return }
        states[kind] = state
        if selectedSection.kind == kind { updateRows() }
    }

    private func updateRows(animatingDifferences: Bool? = nil) {
        let section = selectedSection
        let state = section.kind.flatMap { states[$0] }
        apply([
            FormSection(sectionTitle(section), footer: sectionFooter(section), rows: channelRows(state)),
            FormSection(sectionTitle(.commands), header: String(localized: "WeChat and QQ Commands"), rows: [commandsRow()]),
        ], animatingDifferences: animatingDifferences)
    }

    private func sectionTitle(_ section: Section) -> String {
        switch section {
        case .weChat: "weChat"
        case .qq: "qq"
        case .commands: "commands"
        }
    }

    private func sectionFooter(_ section: Section) -> String? {
        switch section {
        case .weChat:
            return String(localized: """
            A message from WeChat runs as a conversation in the project you choose, and what that turn writes is \
            answered in WeChat. An approval it needs reaches WeChat too; only a command as root is the exception, \
            and that one is approved here with your passcode.
            """)
        case .qq:
            return String(localized: "QQ supports private text messages and replies. Confirm requests that need approval in Apelin.")
        case .commands:
            return nil
        }
    }

    private func channelRows(_ state: ChannelState?) -> [FormRow] {
        guard let state else {
            return [.value("status", title: rowTitle(.status), detail: String(localized: "Connecting…"), style: .value1, systemImage: "dot.radiowaves.left.and.right", detailColor: .secondaryLabel)]
        }
        var rows: [Row] = [.status]
        if state.qrContent != nil { rows.append(.scan) }
        if state.kind == .qqClawBot {
            if state.account != nil {
                if state.qqPairingCommand != nil { rows.append(.pair) }
                rows.append(.enabled)
                if state.qqOpenID != nil { rows.append(.qqOpenID) }
                rows.append(.signOut)
            } else if state.phase == .starting || state.phase == .waitingForScan {
                rows.append(.signOut)
            } else {
                rows.append(.signIn)
            }
        } else {
            if state.phase == .needsCode { rows.append(.code) }
            rows.append(state.phase == .signedIn || state.phase == .failed ? .signOut : .signIn)
        }
        rows.append(.project)
        rows.append(.approvalMode)
        if state.kind == .qqClawBot {
            if state.account == nil, rows.contains(.signIn) { rows.append(.manualSignIn) }
            rows.append(.qqUnpairedDMs)
        }
        return rows.map { formRow($0, state: state) }
    }

    private func formRow(_ row: Row, state: ChannelState) -> FormRow {
        let kind = state.kind
        switch row {
        case .status:
            return .value("status", title: rowTitle(.status), detail: statusDetail(state), style: .value1, systemImage: "dot.radiowaves.left.and.right", detailColor: .secondaryLabel)
        case .enabled:
            return .value(
                "enabled", title: rowTitle(.enabled), style: .value1, systemImage: "power",
                toggle: state.enabled, onToggle: { [weak self] enabled in
                    guard enabled != state.enabled else { return }
                    self?.change(kind) {
                        try await ApelinService.app.channelConfigure(enabled: enabled, kind: kind)
                    }
                },
            )
        case .scan:
            return qrRow(state)
        case .code:
            return .action("code", title: rowTitle(.code), systemImage: "number.square") { [weak self] in self?.askForNumber() }
        case .signIn:
            return .value(
                "signIn", title: rowTitle(.signIn, kind: state.kind), style: .value1, systemImage: "qrcode.viewfinder", accessory: .disclosureIndicator,
                onSelect: { [weak self] in
                    self?.change(kind) { try await ApelinService.app.channelSignIn(kind: kind) }
                },
            )
        case .manualSignIn:
            return .action("manualSignIn", title: rowTitle(.manualSignIn), systemImage: "key") { [weak self] in self?.askForQQCredentials() }
        case .pair:
            return .value(
                "pair", title: rowTitle(.pair), style: .value1, systemImage: "link", textColor: .tintColor, accessory: .disclosureIndicator, onSelect: { [weak self] in
                    if let command = self?.states[kind]?.qqPairingCommand { self?.showQQPairing(command) }
                },
            )
        case .qqOpenID:
            return .value(
                "qqOpenID", title: rowTitle(.qqOpenID), detail: state.qqOpenID, style: .value1, systemImage: "person.text.rectangle",
                accessory: .disclosureIndicator, copyText: state.qqOpenID, onSelect: { [weak self] in
                    if let openID = self?.states[kind]?.qqOpenID { self?.showQQOpenID(openID) }
                },
            )
        case .qqUnpairedDMs:
            return .value(
                "qqUnpairedDMs", title: rowTitle(.qqUnpairedDMs), detail: unpairedDMTitle(state.qqAllowsUnpairedDMs == true),
                style: .value1, systemImage: "person.badge.plus", accessory: .disclosureIndicator, onSelect: { [weak self] in
                    self?.chooseUnpairedDMs()
                },
            )
        case .signOut:
            return .action("signOut", title: rowTitle(.signOut), systemImage: "rectangle.portrait.and.arrow.right", destructive: true) { [weak self] in
                self?.change(kind) { try await ApelinService.app.channelSignOut(kind: kind) }
            }
        case .project:
            return .value(
                "project", title: rowTitle(.project), detail: state.projectName ?? String(localized: "General Chat"),
                style: .value1, systemImage: "folder", accessory: .disclosureIndicator, onSelect: { [weak self] in
                    self?.chooseProject(for: kind)
                },
            )
        case .approvalMode:
            return .value(
                "approvalMode", title: rowTitle(.approvalMode), detail: AgentPermissions.title(for: state.approvalMode),
                style: .value1, systemImage: "lock.shield", accessory: .disclosureIndicator, onSelect: { [weak self] in
                    self?.chooseApprovalMode(for: kind)
                },
            )
        case .commands:
            return commandsRow()
        }
    }

    private func qrRow(_ state: ChannelState) -> FormRow {
        let kind = state.kind
        guard let qr = state.qrContent, let image = Self.qrImage(qr) else {
            return .waiting("scan", text: String(localized: "Starting…"))
        }
        let cell = Self.makeQRCell(image: image, title: qrTitle(for: kind))
        return .view("scan", cell: cell, tag: qr, selectable: true, onSelect: { [weak self] in
            guard let self, let qr = self.states[kind]?.qrContent, let image = Self.qrImage(qr) else { return }
            let page = QRCodeController(image: image, codeTitle: self.qrTitle(for: kind))
            self.present(UINavigationController(rootViewController: page), animated: true)
        })
    }

    private func commandsRow() -> FormRow {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var configuration = UIListContentConfiguration.cell()
        configuration.text = Self.commandGuide
        configuration.textProperties.numberOfLines = 0
        configuration.textProperties.font = .preferredFont(forTextStyle: .footnote)
        configuration.textProperties.color = .secondaryLabel
        cell.contentConfiguration = configuration
        cell.selectionStyle = .none
        return .view("commands", cell: cell)
    }

    private static func makeQRCell(image: UIImage, title: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = title
        cell.accessibilityTraits = [.button]
        let qrView = UIImageView(image: image)
        qrView.contentMode = .scaleAspectFit
        qrView.translatesAutoresizingMaskIntoConstraints = false
        qrView.isAccessibilityElement = false
        cell.contentView.addSubview(qrView)
        let margins = cell.contentView.layoutMarginsGuide
        let preferred = qrView.heightAnchor.constraint(equalToConstant: 240)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            qrView.centerXAnchor.constraint(equalTo: margins.centerXAnchor),
            qrView.topAnchor.constraint(equalTo: margins.topAnchor),
            qrView.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            qrView.widthAnchor.constraint(equalTo: qrView.heightAnchor),
            qrView.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
            qrView.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            qrView.widthAnchor.constraint(lessThanOrEqualTo: margins.widthAnchor),
            preferred,
        ])
        return cell
    }

    private func statusDetail(_ state: ChannelState) -> String {
        if state.qqPairingCommand != nil { return String(localized: "Waiting for QQ pairing") }
        if let account = state.account, !account.isEmpty, state.phase == .signedIn, !state.listening, state.message == nil {
            return String(localized: "Signed in as \(account)")
        }
        if state.listening { return String(localized: "Connected") }
        if let message = state.message { return message }
        switch state.phase {
        case .off: return state.account == nil && state.signedInAt == nil
            ? String(localized: "Not Signed In") : String(localized: "Disconnected")
        case .starting: return String(localized: "Starting…")
        case .waitingForScan, .scanned: return String(localized: "Waiting for a scan")
        case .needsCode: return String(localized: "Needs a number")
        case .signedIn: return String(localized: "Signed in")
        case .failed: return String(localized: "Sign-in failed")
        }
    }

    private func rowTitle(_ row: Row, kind: ChannelKind? = nil) -> String {
        switch row {
        case .status: String(localized: "Connection Status")
        case .enabled: String(localized: "Enabled")
        case .scan, .commands: ""
        case .code: String(localized: "Enter the number WeChat shows")
        case .signIn: kind == .weChatClawBot ? String(localized: "Scan to Sign In") : String(localized: "Sign In")
        case .manualSignIn: String(localized: "Connect with AppID and AppSecret")
        case .pair: String(localized: "Pair QQ account")
        case .qqOpenID: String(localized: "QQ OpenID")
        case .qqUnpairedDMs: String(localized: "Skip Pairing")
        case .signOut: String(localized: "Sign Out")
        case .project: String(localized: "Project")
        case .approvalMode: String(localized: "Permission Mode")
        }
    }

    private static var commandGuide: String {
        let shared = String(localized: "/help — Show help in WeChat and QQ.")
        let commands = String(localized: """
        /sessions — list conversations
        /use <number> — switch conversations; /use new starts one
        /current — show the current conversation
        /workspace — list projects; /workspace <number> selects a project
        /model — list models; /model <number> picks one
        /effort <lo|mid|hi> — set reasoning effort
        /send <path> — send a file from the conversation’s project
        """)
        let qq = String(localized: "QQ: These commands require a paired account. /sessions lists only that account’s QQ conversations. /send accepts project-relative files up to 3 MiB.")
        return shared + "\n\n" + commands + "\n\n" + qq
    }

    /// The code drawn as a QR code, sharp at any size: the filter's own
    /// output is a few pixels across.
    private static func qrImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // One size whatever the code's version: a longer code is denser, not
        // wider, so the page keeps the rows that explain it and a phone still
        // scans it from the screen.
        let side: CGFloat = 600
        let scale = side / max(output.extent.width, output.extent.height)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // The white margin a scanner needs around the code.
        let margin = side * 0.08
        let canvas = CGRect(x: 0, y: 0, width: side + margin * 2, height: side + margin * 2)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas)
        let placed = scaled.transformed(by: CGAffineTransform(
            translationX: margin - scaled.extent.origin.x,
            y: margin - scaled.extent.origin.y,
        ))
        guard let cgImage = CIContext().createCGImage(placed.composited(over: white), from: canvas) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    // MARK: What a row does

    /// Serialize changes to the same channel and invalidate any older status read.
    private func change(_ kind: ChannelKind, _ operation: @escaping @Sendable () async throws -> ChannelState) {
        guard changing.insert(kind).inserted else { return }
        changeRevisions[kind, default: 0] += 1
        Task { [weak self] in
            defer { self?.changing.remove(kind) }
            do {
                let state = try await operation()
                self?.apply(state, for: kind)
            } catch {
                self?.presentNotice(title: "Could Not Connect", message: error.readableMessage)
            }
        }
    }

    private func askForQQCredentials() {
        let alert = UIAlertController(title: rowTitle(.manualSignIn), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "AppID"
            field.accessibilityLabel = "AppID"
            field.keyboardType = .default
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addTextField { field in
            // iOS gives a secure field the system keyboard and refuses every
            // third-party one to it, so the AppSecret is a plain field: the
            // reader's own keyboard works here, and what they type is visible
            // in this alert, which closes the moment they tap Connect.
            field.placeholder = "AppSecret"
            field.accessibilityLabel = "AppSecret"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Connect"), style: .default) { [weak self, weak alert] _ in
            guard let fields = alert?.textFields, fields.count == 2,
                  let appID = fields[0].text, let secret = fields[1].text else { return }
            fields[1].text = nil
            let id = appID.trimmingCharacters(in: .whitespacesAndNewlines)
            let password = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.change(.qqClawBot) {
                try await ApelinService.app.channelSignInQQ(appID: id, appSecret: password)
            }
        })
        present(alert, animated: true)
    }

    /// The paired account's OpenID, read-only: a plugin that signs in to the
    /// bot with its own AppID and AppSecret fills this in, and there is no
    /// other place on the device to read it.
    private func showQQOpenID(_ openID: String) {
        let alert = UIAlertController(title: rowTitle(.qqOpenID), message: openID, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Copy"), style: .default) { _ in
            UIPasteboard.general.setItems([["public.utf8-plain-text": openID]], options: [
                .localOnly: true, .expirationDate: Date().addingTimeInterval(300),
            ])
        })
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .cancel))
        present(alert, animated: true)
    }

    private func showQQPairing(_ command: String) {
        let instructions = String(localized: "Send this command to your bot in a private QQ chat. If it expires, reopen this prompt for the current command.")
        let alert = UIAlertController(title: rowTitle(.pair), message: instructions + "\n\n" + command, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Copy"), style: .default) { _ in
            UIPasteboard.general.setItems([["public.utf8-plain-text": command]], options: [
                .localOnly: true, .expirationDate: Date().addingTimeInterval(300),
            ])
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func askForNumber() {
        let alert = UIAlertController(
            title: String(localized: "Enter the number WeChat shows"),
            message: nil,
            preferredStyle: .alert,
        )
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.accessibilityLabel = String(localized: "Number")
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .default) { [weak self, weak alert] _ in
            guard let code = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces), !code.isEmpty else {
                return
            }
            self?.change(.weChatClawBot) { try await ApelinService.app.channelVerifyCode(code) }
        })
        present(alert, animated: true)
    }

    private func unpairedDMTitle(_ allowed: Bool) -> String {
        allowed ? String(localized: "Allow") : String(localized: "Do Not Allow")
    }

    private func chooseUnpairedDMs() {
        let sheet = UIAlertController(
            title: rowTitle(.qqUnpairedDMs),
            message: String(localized: "Allow lets unpaired users who can message the connected QQ bot start their own temporary chats. Do Not Allow restricts chat to the paired account. Scheduled task notifications are sent only to the paired account. To pair for notifications, choose Do Not Allow, then Pair QQ Account."),
            preferredStyle: .actionSheet,
        )
        for allowed in [false, true] {
            sheet.addAction(UIAlertAction(title: unpairedDMTitle(allowed), style: .default) { [weak self] _ in
                self?.change(.qqClawBot) {
                    try await ApelinService.app.channelConfigure(kind: .qqClawBot, qqAllowsUnpairedDMs: allowed)
                }
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        presentSheet(sheet)
    }

    private func chooseProject(for kind: ChannelKind) {
        let sheet = UIAlertController(title: String(localized: "Project"), message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: String(localized: "General Chat"), style: .default) { [weak self] _ in
            self?.change(kind) { try await ApelinService.app.channelConfigure(clearsProject: true, kind: kind) }
        })
        for name in Self.projectNames() {
            sheet.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                self?.change(kind) { try await ApelinService.app.channelConfigure(projectName: name, kind: kind) }
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        presentSheet(sheet)
    }

    private func chooseApprovalMode(for kind: ChannelKind) {
        let sheet = UIAlertController(
            title: String(localized: "Permission Mode"),
            message: kind == .qqClawBot ? AgentPermissions.explanation : nil,
            preferredStyle: .actionSheet,
        )
        for mode in [ApprovalMode.relaxed, .confirm, .full] {
            sheet.addAction(UIAlertAction(title: AgentPermissions.title(for: mode), style: .default) { [weak self] _ in
                self?.change(kind) { try await ApelinService.app.channelConfigure(approvalMode: mode, kind: kind) }
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        presentSheet(sheet)
    }

    private func presentSheet(_ sheet: UIAlertController) {
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    /// The projects on this device, by the folders `Projects/` holds: a name
    /// the host resolves the same way.
    private static func projectNames() -> [String] {
        let folder = DataFolder.app.projects
        let names = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
        )) ?? []
        return names.compactMap { url in
            let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard directory else { return nil }
            let name = url.lastPathComponent
            return ProjectName.validate(name) == nil ? name : nil
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// The sign-in code alone, as large as the screen allows and zoomable: what
/// a second phone photographs or scans when the page's own row is too small.
/// Nothing here signs anything in — the code is the host's, and this page
/// only draws it.
final class QRCodeController: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()

    init(image: UIImage, codeTitle: String) {
        self.image = image
        super.init(nibName: nil, bundle: nil)
        title = codeTitle
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Done"),
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(image:)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        view.addSubview(scrollView)
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = title
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)
        let visible = scrollView.frameLayoutGuide
        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: content.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            imageView.widthAnchor.constraint(equalTo: visible.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: visible.heightAnchor),
        ])
    }

    @objc dynamic func viewForZooming(in _: UIScrollView) -> UIView? {
        imageView
    }
}

/// The app's models, as the WeChat channel hears them.
///
/// Settings ▸ Models is the app's own preference (`EnabledModels`), and the
/// channel lives in the session host, which cannot read it: the list is handed
/// over instead (`channelConfigure.enabledModels`), so `/model` in WeChat
/// offers a phone the models this device offers and nothing a provider merely
/// lists. Handed over when it changes and whenever the channel's own page is
/// opened; the host keeps it, so a launch does not have to.
@MainActor
enum WeChatModelList {
    /// What was last accepted by the host, so a page opening again sends
    /// nothing new.
    private static var pushed: [String: [String]]?
    private static var pushedGroups: [AgentModelGroup]?

    static func pushIfChanged() async {
        let models = EnabledModels.selectedModelIDs()
        let groups = ModelGroupStore.groups
        guard models != pushed || groups != pushedGroups else { return }
        do {
            _ = try await ApelinService.app.channelConfigure(enabledModels: models, modelGroups: groups)
            pushed = models
            pushedGroups = groups
        } catch {
            // The background service is not there yet: the next change or
            // page tries again.
        }
    }
}

/// The language Apelin's own interface is in (`Bundle.main`'s, which follows
/// the per-app language set in Settings ▸ Apelin). The channel lives in the
/// session host, and a daemon reads the *system's* locale — usually English —
/// so a WeChat reply would otherwise come back in a language the app never
/// shows. Handed over the same way the model list is: at launch, when the
/// channel's page opens, and when Settings ▸ Models changes.
@MainActor
enum ChannelLanguage {
    private static var pushed: String?

    /// The localization the app itself is running in: `zh-Hans`, `zh-Hant`,
    /// `en`, and the ten others the app ships.
    static var current: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// `retries` waits for the host to come up: at launch it may still be
    /// starting, and the phone's own language is the wrong fallback for an
    /// app the reader set to another one.
    static func pushWeChatIfChanged(retries: Int = 1) async {
        let language = current
        guard language != pushed else { return }
        for attempt in 0 ..< max(1, retries) {
            do {
                _ = try await ApelinService.app.channelConfigure(language: language)
                pushed = language
                return
            } catch {
                guard attempt + 1 < retries else { return }
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            }
        }
    }
}
