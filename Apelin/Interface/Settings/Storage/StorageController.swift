import ApelinCore
import SPIndicator
import Then
import UIKit

/// Settings ▸ Storage: what Apelin keeps on the device, measured only while
/// this page is open and one area at a time, so a figure appears as soon as
/// its own walk ends and nothing waits on the largest folder.
///
/// Two kinds of clearing. The app empties the folders nothing indexes
/// (builds, temporary files, exports, logs, backups) through `StorageKeeper`.
/// A project and a conversation belong to the runtime that shows them: they
/// are deleted through it, so the sidebar and the chat list forget them too.
/// An SDK and a toolchain are removed on their own pages, which this one only
/// opens.
final class StorageController: FormTableController {
    /// Measured here, and deleted by the runtime or a page of its own.
    static let areas: [StorageArea] = [.projects, .chats, .sessions, .sdks, .toolchains]
    /// Emptied by the app.
    static let purgeable: [StorageArea] = [.builds, .temporary, .exports, .logs, .backups]

    private var usage: [StorageArea: StorageUsage] = [:]
    private var disk: StorageDisk?
    private var measuring: [StorageArea: Task<Void, Never>] = [:]
    private var diskTask: Task<Void, Never>?
    private var working = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Storage")
        navigationItem.backButtonDisplayMode = .minimal
        refreshControl = UIRefreshControl().then {
            $0.addAction(UIAction { [weak self] _ in self?.measureAll() }, for: .valueChanged)
        }
        updateRows()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        measureAll()
    }

    /// Nothing is measured while the page is away: the walks stop with it.
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        measuring.values.forEach { $0.cancel() }
        measuring.removeAll()
        diskTask?.cancel()
        diskTask = nil
    }

    // MARK: - Measuring

    private func measureAll() {
        measureDisk()
        for area in Self.areas + Self.purgeable {
            measure(area, children: false)
        }
        updateRows()
    }

    func measure(_ area: StorageArea, children: Bool) {
        measuring[area]?.cancel()
        let data = DataFolder.app
        let installRoot = Self.installRoot
        measuring[area] = Task { [weak self] in
            let measured = await Task.detached(priority: .utility) {
                StorageKeeper.measure(area, data: data, installRoot: installRoot, children: children)
            }.value
            guard !Task.isCancelled, let self else { return }
            usage[area] = measured
            measuring[area] = nil
            refreshControl?.endRefreshing()
            updateRows()
        }
    }

    private func measureDisk() {
        diskTask?.cancel()
        let root = DataFolder.app.root
        diskTask = Task { [weak self] in
            let measured = await Task.detached(priority: .utility) {
                StorageKeeper.disk(at: root)
            }.value
            guard !Task.isCancelled, let self else { return }
            disk = measured
            updateRows()
        }
    }

    /// Where Apelin's payload lives: a roothide bootstrap's own root, or the
    /// bootstrap prefix the app bundle sits under on a rootless one.
    static var installRoot: String {
        let bundle = Bundle.main.bundlePath
        if let root = RoothideRoot.containing(bundle) { return root }
        if let range = bundle.range(of: "/Applications/", options: .backwards) {
            let prefix = String(bundle[..<range.lowerBound])
            return prefix.isEmpty ? "/" : prefix
        }
        return "/"
    }

    // MARK: - Rows

    private func header(for section: Int) -> String? {
        switch section {
        case 0: nil
        case 1: String(localized: "On This Device")
        case 2: String(localized: "Can Be Cleared")
        default: nil
        }
    }

    private func updateRows() {
        let diskRow: FormRow = .value(
            "disk",
            title: String(localized: "Device Storage"),
            detail: diskText,
            systemImage: "internaldrive",
            detailColor: .secondaryLabel, textLines: 1, detailLines: 1,
        )
        let areaRows: [FormRow] = Self.areas.map { area in
            .value(
                area.rawValue,
                title: Self.name(of: area),
                detail: text(for: area),
                systemImage: "folder",
                detailColor: .secondaryLabel, textLines: 1, detailLines: 1,
                accessory: .disclosureIndicator,
                onSelect: { [weak self] in self?.open(area) },
            )
        }
        var purgeRows: [FormRow] = Self.purgeable.map { area in
            .value(
                area.rawValue,
                title: Self.name(of: area),
                detail: text(for: area),
                systemImage: "trash",
                tint: .systemRed, textColor: .systemRed,
                detailColor: .secondaryLabel, textLines: 1, detailLines: 1,
                enabled: !working,
                onSelect: { [weak self] in self?.confirmPurge([area]) },
            )
        }
        purgeRows.append(.value(
            "purgeAll",
            title: String(localized: "Clear Everything Above"),
            detail: purgeableText,
            systemImage: "trash",
            tint: .systemRed, textColor: .systemRed,
            detailColor: .secondaryLabel, textLines: 1, detailLines: 1,
            enabled: !working,
            onSelect: { [weak self] in self?.confirmPurge(Self.purgeable) },
        ))
        apply([
            FormSection("disk", rows: [diskRow]),
            FormSection(
                "areas",
                header: header(for: 1),
                footer: String(localized: "A project and a conversation are deleted here for good, with their Git history and their messages. SDKs and toolchains are removed on their own pages."),
                rows: areaRows,
            ),
            FormSection(
                "purgeable",
                header: header(for: 2),
                footer: String(localized: "Apelin empties these folders itself. A build folder written in the last hour is left alone, in case a build is still using it."),
                rows: purgeRows,
            ),
        ], animatingDifferences: false)
    }

    private var diskText: String? {
        guard let disk else { return String(localized: "Reading…") }
        let available = ByteCountFormatter.string(fromByteCount: disk.available, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: disk.total, countStyle: .file)
        return String(localized: "\(available) available of \(total)")
    }

    /// What every purgeable area would give back, once each has been measured.
    private var purgeableText: String? {
        if let failed = Self.purgeable.first(where: { usage[$0]?.failure != nil }) {
            return "\(Self.name(of: failed)) — \(String(localized: "Unable to Read"))"
        }
        let measured = Self.purgeable.compactMap { usage[$0] }
        guard measured.count == Self.purgeable.count else { return String(localized: "Reading…") }
        let bytes = measured.reduce(Int64(0)) { $0 + $1.bytes }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// A measured area's size, or why it has none yet.
    private func text(for area: StorageArea) -> String {
        if let measured = usage[area] {
            guard measured.failure == nil else { return String(localized: "Unable to Read") }
            return Self.format(measured.bytes)
        }
        return measuring[area] == nil ? "" : String(localized: "Reading…")
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func name(of area: StorageArea) -> String {
        switch area {
        case .builds: String(localized: "Builds")
        case .temporary: String(localized: "Temporary Files")
        case .exports: String(localized: "Exports")
        case .logs: String(localized: "Logs")
        case .backups: String(localized: "Editing Backups")
        case .projects: String(localized: "Projects")
        case .chats: String(localized: "Conversations")
        case .sessions: String(localized: "Session Records")
        case .sdks: String(localized: "SDKs")
        case .toolchains: String(localized: "Toolchains")
        }
    }

    // MARK: - Opening the pages of the areas holding a model

    private func open(_ area: StorageArea) {
        switch area {
        case .projects:
            guard let runtime = ChatRuntime.active else { return }
            navigationController?.pushViewController(StorageProjectsController(runtime: runtime), animated: true)
        case .chats:
            guard let runtime = ChatRuntime.active else { return }
            navigationController?.pushViewController(StorageConversationsController(runtime: runtime), animated: true)
        case .sessions:
            confirmClearSessions()
        case .sdks:
            navigationController?.pushViewController(SDKListController(), animated: true)
        case .toolchains:
            navigationController?.pushViewController(ToolchainController(), animated: true)
        case .builds, .temporary, .exports, .logs, .backups:
            break
        }
    }

    /// A session holds where a conversation was in its work, not its answers:
    /// every conversation stays readable and loses only the ability to pick up
    /// where it was.
    private func confirmClearSessions() {
        guard !(ChatRuntime.active?.summaries.contains { $0.isWorking } ?? false) else {
            presentNotice(
                title: "A Conversation Is Running",
                message: "Wait for it to finish, then clear the session records.",
            )
            return
        }
        presentTextInput(
            title: "Clear Session Records?",
            message: """
            Every conversation stays and reads as it does now, but none of them can be continued where it \
            was: the next message starts its session again. Type DELETE to clear them.
            """,
            placeholder: "DELETE",
            doneTitle: "Clear",
        ) { [weak self] typed in
            guard typed == "DELETE" else { return }
            self?.clearSessions()
        }
    }

    private func clearSessions() {
        guard !working else { return }
        working = true
        updateRows()
        let data = DataFolder.app
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> Result<Int, Error> in
                Result { try StorageKeeper.clearSessions(data: data) }
            }.value
            guard let self else { return }
            working = false
            switch result {
            case let .success(removed):
                if removed > 0 {
                    SPIndicator.present(title: String(localized: "Cleared"), preset: .done, haptic: .success)
                }
            case .failure:
                presentNotice(title: "Unable to Clear", message: String(localized: "The session records could not be cleared."))
            }
            measure(.sessions, children: false)
        }
    }

    // MARK: - Emptying the folders no model indexes

    private func confirmPurge(_ areas: [StorageArea]) {
        guard !areas.isEmpty, !working else { return }
        let bytes = areas.compactMap { usage[$0]?.failure == nil ? usage[$0] : nil }
            .reduce(Int64(0)) { $0 + $1.bytes }
        let size = Self.format(bytes)
        if areas.count == 1, let area = areas.first {
            presentConfirmation(
                title: "Clear \(Self.name(of: area))?",
                message: "\(size) is deleted. Nothing else is touched.",
                confirmTitle: "Clear",
                destructive: true,
            ) { [weak self] in
                self?.purge(areas)
            }
            return
        }
        presentConfirmation(
            title: "Clear Everything Above?",
            message: "Builds, temporary files, exports, logs and backups go: \(size) in all.",
            confirmTitle: "Clear",
            destructive: true,
        ) { [weak self] in
            self?.purge(areas)
        }
    }

    private func purge(_ areas: [StorageArea]) {
        guard !working else { return }
        working = true
        updateRows()
        let data = DataFolder.app
        let installRoot = Self.installRoot
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> Result<Int64, Error> in
                Result {
                    var reclaimed: Int64 = 0
                    for area in areas {
                        reclaimed += try StorageKeeper.purge(area, data: data, installRoot: installRoot)
                    }
                    return reclaimed
                }
            }.value
            guard let self else { return }
            working = false
            switch result {
            case .success:
                SPIndicator.present(title: String(localized: "Cleared"), preset: .done, haptic: .success)
                measureDisk()
                for area in areas {
                    measure(area, children: false)
                }
            case let .failure(error):
                presentNotice(title: "Unable to Clear", message: error.readableMessage)
            }
            updateRows()
        }
    }
}
