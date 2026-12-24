import ApelinProtocol
import UIKit

final class PermissionModeController: FormTableController {
    // The approval mode, and below it the screen switches: Ask Before Using
    // the Screen, which holds in every mode, and — shown while that one is
    // off — Let the Agent Unlock the Device, which needs this device's
    // passcode saved and tested first (owner, 2026-11-27; the Device Passcode
    // page it pushes was its own row before).
    private let modes: [ApprovalMode] = [.confirm, .relaxed, .full]

    /// What apelin-diagnostics last answered about the device's passcode; nil
    /// until it has. Read when the page appears, and before the unlock switch
    /// is turned on for the first time.
    private var passcodeState: DevicePasscodeState?
    /// Asking apelin-diagnostics whether a passcode is saved, so the switch
    /// stays where the reader left it until the answer is in.
    private var isResolvingUnlock = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Permission Mode")
        updateRows()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadPasscodeState()
    }

    @objc private dynamic func updateRows() {
        var sections: [FormSection] = [
            FormSection("modes", footer: AgentPermissions.explanation, rows: modes.map { mode in
                .checkmark("mode.\(mode.rawValue)", title: AgentPermissions.title(for: mode), systemImage: mode == .confirm ? "lock.shield" : (mode == .relaxed ? "lock.open" : "exclamationmark.shield"), selected: mode == AgentPermissions.mode) { [weak self] in
                    self?.choose(mode)
                }
            }),
            FormSection(
                "screen",
                footer: String(localized: "While this is on, the agent asks you before it opens an app or a link, reads what is on the screen, acts on it, or takes a screenshot, through Apelin’s screen tools or icli, in every permission mode. Turning it off applies to open chats immediately."),
                rows: [.toggle("screen", title: String(localized: "Ask Before Using the Screen"), systemImage: "iphone", isOn: AgentPermissions.asksBeforeScreen) { [weak self] on in
                    AgentPermissions.asksBeforeScreen = on
                    self?.updateRows()
                }],
            ),
        ]
        // Let the Agent Unlock the Device is a group of its own, shown while
        // Ask Before Using the Screen is off, so it reads with its own
        // explanation under it rather than crowding the screen switch.
        if !AgentPermissions.asksBeforeScreen {
            var rows: [FormRow] = [
                .value(
                    "unlock", title: String(localized: "Let the Agent Unlock the Device"), systemImage: "lock.open",
                    toggle: AgentPermissions.allowsUnlock,
                    onToggle: { [weak self] on in self?.allowsUnlockChanged(on) },
                    enabled: !isResolvingUnlock,
                ),
            ]
            if AgentPermissions.allowsUnlock, passcodeState?.saved == true {
                rows.append(.value(
                    "passcode", title: String(localized: "Device Passcode"), detail: String(localized: "Saved"),
                    systemImage: "key", accessory: .disclosureIndicator,
                    onSelect: { [weak self] in self?.presentPasscodePage() },
                ))
            }
            sections.append(FormSection(
                "unlock",
                footer: String(localized: "While this is on, the agent can press unlock on the Lock Screen by itself, using the passcode you save and test here, so work that needs the screen can carry on while the device is locked. A device with no passcode needs none, and the passcode stays in this device’s keychain: the agent never sees it. Each chat follows a change when you send its next message."),
                rows: rows,
            ))
        }
        apply(sections)
    }

    // MARK: - The passcode the unlock switch needs

    /// Whether a passcode is saved, so the unlock switch knows what turning it
    /// on costs: no passcode on this device, one already tested, or one to
    /// save. Read when the page appears and again after the page that saves
    /// one comes back.
    private func reloadPasscodeState() {
        Task { [weak self] in
            let answer = try? await ApelinService.app.devicePasscodeState()
            guard let self else { return }
            passcodeState = answer
            updateRows()
        }
    }

    /// Turns the switch on when the device needs no passcode or one is
    /// already saved and tested; otherwise sends the reader to the page that
    /// tests one, which turns it on when that passed.
    private func usePasscode(_ state: DevicePasscodeState) {
        if state.saved || state.device == .noPasscode {
            AgentPermissions.allowsUnlock = true
            updateRows()
        } else {
            presentPasscodePage()
        }
    }

    private func resolvePasscode() {
        isResolvingUnlock = true
        updateRows()
        Task { [weak self] in
            let answer = try? await ApelinService.app.devicePasscodeState()
            guard let self else { return }
            isResolvingUnlock = false
            passcodeState = answer
            if let answer {
                usePasscode(answer)
            } else {
                updateRows()
            }
        }
    }

    private func allowsUnlockChanged(_ on: Bool) {
        guard on else {
            AgentPermissions.allowsUnlock = false
            updateRows()
            return
        }
        if let passcodeState {
            usePasscode(passcodeState)
        } else {
            // Nothing is on until the passcode question is settled: the switch
            // goes back, and the page that tests one turns it on when it can.
            resolvePasscode()
        }
    }

    /// Settings ▸ Permission Mode ▸ Device Passcode: the passcode itself,
    /// tested and saved before the unlock switch may rest on it, and removed
    /// from the same page.
    private func presentPasscodePage() {
        let page = DevicePasscodeController()
        page.onSaved = { [weak self] in
            AgentPermissions.allowsUnlock = true
            self?.reloadPasscodeState()
        }
        navigationController?.pushViewController(page, animated: true)
    }

    private func choose(_ mode: ApprovalMode) {
        let current = AgentPermissions.mode
        guard mode != current else { return }
        switch mode {
        // Root without asking requires prose confirmation plus device-owner authentication.
        case .full:
            presentConfirmation(
                title: "Enable Full Mode?",
                message: "The agent can run commands as root without asking, with full control of this device. Open chats switch immediately.",
                confirmTitle: "Enable Full Mode",
                destructive: true,
            ) { [weak self] in
                Task { @MainActor in
                    guard await DeviceOwnerCheck.confirm(reason: String(localized: "Let the agent run commands as root without asking.")) else { return }
                    self?.save(mode)
                }
            }
        case .relaxed where current == .confirm:
            presentConfirmation(
                title: "Enable Relaxed Mode?",
                message: "The agent can run commands and make changes without asking, within the app’s permissions. Open chats switch immediately.",
                confirmTitle: "Enable Relaxed Mode",
            ) { [weak self] in self?.save(mode) }
        default:
            save(mode)
        }
    }

    private func save(_ mode: ApprovalMode) {
        AgentPermissions.mode = mode
        updateRows()
    }
}
