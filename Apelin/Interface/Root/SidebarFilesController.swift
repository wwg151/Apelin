import ApelinCore
import QuickLook
import SnapKit
import Then
import UIKit

/// The last page of the sidebar, ported from Luros in a simpler form: the open
/// workspace's folder, a directory at a time, under a search field that stays
/// where it is. A folder opens where it stands; a file opens in the editor or
/// Quick Look.
final class SidebarFilesController: UIViewController, UITableViewDelegate {
    var onPresent: ((UIViewController) -> Void)?

    private struct Row: Equatable {
        let id: String
        let title: String
        let detail: String?
        let isDirectory: Bool
    }

    private var project: ProjectSummary?
    private var root: URL?
    private var directory: URL?
    private var entries: [FileBrowserEntry] = []
    private var query = ""
    private var loader: Task<Void, Never>?
    private let policy = FileBrowserPolicy(
        dataFolder: DataFolder.app.root,
        bootstrapRoot: FileBrowserLocations.bootstrapRoot(bundlePath: Bundle.main.bundlePath),
    )

    private lazy var searchField = SidebarSearchField(placeholder: "Search files").then {
        $0.onChange = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard trimmed != query else { return }
            query = trimmed
            applySnapshot()
        }
    }

    private lazy var browseButton = UIButton(type: .system).then {
        $0.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        $0.accessibilityLabel = String(localized: "Browse Files")
        $0.addAction(UIAction { [weak self] _ in self?.browseHere() }, for: .touchUpInside)
    }

    private lazy var backButton = UIButton(type: .system).then {
        $0.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
        $0.setTitle(String(localized: "Back"), for: .normal)
        $0.tintColor = .label
        $0.contentHorizontalAlignment = .leading
        $0.accessibilityLabel = String(localized: "Back")
        $0.addAction(UIAction { [weak self] _ in self?.goUp() }, for: .touchUpInside)
        $0.isHidden = true
    }

    private lazy var pathLabel = UILabel().then {
        $0.font = UIFont.preferredFont(forTextStyle: .footnote)
        $0.textColor = .secondaryLabel
        $0.lineBreakMode = .byTruncatingHead
        $0.adjustsFontForContentSizeCategory = true
    }

    private lazy var pathRow = UIStackView(arrangedSubviews: [backButton, pathLabel]).then {
        $0.axis = .horizontal
        $0.alignment = .center
        $0.spacing = 6
    }

    private let emptyView = EmptyStateView(symbolName: "doc.text", text: String(localized: "No files yet."), showsText: true)
    private let generalEmptyView = EmptyStateView(symbolName: "folder", text: String(localized: "Open a workspace to see its files."), showsText: true)

    private let tableView = FirstFillTableView(frame: .zero, style: .plain).then {
        $0.backgroundColor = .clear
        $0.register(UITableViewCell.self, forCellReuseIdentifier: "file")
        $0.rowHeight = UITableView.automaticDimension
        $0.estimatedRowHeight = 44
    }

    private lazy var dataSource = TableDataSource<Int, String, Row>(tableView: tableView, identifier: \.id) { table, indexPath, row in
        let cell = table.dequeueReusableCell(withIdentifier: "file", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.secondaryText = row.detail
        content.secondaryTextProperties.font = UIFont.preferredFont(forTextStyle: .footnote)
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: row.isDirectory ? "folder" : "doc.text")
        content.imageProperties.tintColor = row.isDirectory ? .systemBlue : .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = row.isDirectory ? .disclosureIndicator : .none
        cell.backgroundView = UIView()
        cell.selectedBackgroundView = UIView()
        return cell
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(searchField)
        view.addSubview(browseButton)
        view.addSubview(pathRow)
        view.addSubview(tableView)
        searchField.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(2)
            make.leading.equalToSuperview().offset(16)
            make.trailing.equalTo(browseButton.snp.leading).offset(-8)
        }
        browseButton.snp.makeConstraints { make in
            make.centerY.equalTo(searchField)
            make.trailing.equalToSuperview().offset(-16)
            make.size.equalTo(40)
        }
        backButton.snp.makeConstraints { make in
            make.height.equalTo(28)
        }
        pathRow.snp.makeConstraints { make in
            make.top.equalTo(searchField.snp.bottom).offset(8)
            make.leading.equalToSuperview().offset(16)
            make.trailing.equalToSuperview().offset(-16)
        }
        tableView.snp.makeConstraints { make in
            make.top.equalTo(pathRow.snp.bottom).offset(4)
            make.leading.trailing.bottom.equalToSuperview()
        }
        tableView.delegate = self
        applySnapshot()
    }

    // MARK: - What the sidebar asks for

    func update(project: ProjectSummary?) {
        guard project?.name != self.project?.name else { return }
        self.project = project
        query = ""
        searchField.text = ""
        root = project.flatMap { DataFolder.app.project(named: $0.name) }
        directory = root
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        loader?.cancel()
        guard let directory else {
            entries = []
            applySnapshot()
            return
        }
        let target = directory
        loader = Task { [weak self] in
            let listed = await Task.detached(priority: .userInitiated) { FileBrowserListing.list(target) }.value
            guard !Task.isCancelled, self?.directory == target else { return }
            switch listed {
            case let .success(items):
                self?.entries = items
            case let .failure(failure):
                self?.entries = []
                self?.presentNotice(title: "Unable to Read Folder", message: failure.errorDescription ?? "")
            }
            self?.applySnapshot()
        }
    }

    private func applySnapshot() {
        guard isViewLoaded else { return }
        let base = project?.displayTitle
        let relative: String = {
            guard let root, let directory else { return base ?? "" }
            let rootPath = CanonicalPath.resolve(root.path) ?? root.path
            let path = CanonicalPath.resolve(directory.path) ?? directory.path
            if path == rootPath { return base ?? path }
            if path.hasPrefix(rootPath + "/") { return base ?? root.lastPathComponent }
            return path
        }()
        pathLabel.text = relative
        backButton.isHidden = (directory == nil || directory == root)
        browseButton.isEnabled = directory != nil
        browseButton.alpha = directory == nil ? 0.35 : 1
        let needle = query
        let shown = entries.filter { entry in
            needle.isEmpty || entry.name.localizedStandardContains(needle)
        }
        let rows = shown.map { entry in
            Row(
                id: entry.url.path,
                title: entry.name,
                detail: entry.opensAsDirectory ? nil : entry.byteCount.map {
                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                },
                isDirectory: entry.opensAsDirectory,
            )
        }
        let empty = directory == nil ? generalEmptyView : (shown.isEmpty ? emptyView : nil)
        if let empty {
            empty.isHidden = false
            tableView.backgroundView = empty
        } else {
            tableView.backgroundView?.isHidden = true
        }
        dataSource.update([(0, rows)], reconfigure: true, animatingDifferences: false)
    }

    private func goUp() {
        guard let directory, let root, directory != root else { return }
        self.directory = (CanonicalPath.resolve(directory.path) == CanonicalPath.resolve(root.path)) ? root : directory.deletingLastPathComponent()
        query = ""
        searchField.text = ""
        reload()
    }

    private func browseHere() {
        guard let directory else { return }
        if let root {
            FileBrowserPresenter.open(directory: directory, projectRoot: root, from: self)
        } else {
            FileBrowserPresenter.open(directory: directory, from: self)
        }
    }

    private func entry(at indexPath: IndexPath) -> FileBrowserEntry? {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return entries.first { $0.url.path == id }
    }

    private func act(on entry: FileBrowserEntry) {
        if entry.opensAsDirectory {
            if let location = FileBrowserLocation(url: entry.url) {
                directory = location.url
                query = ""
                searchField.text = ""
                reload()
            }
        } else {
            open(entry)
        }
    }

    private func open(_ entry: FileBrowserEntry) {
        if case let .link(target) = entry.kind, target == nil {
            presentNotice(title: "Unable to Open File", message: FileBrowserListing.openReason(for: entry.url).errorDescription ?? "")
            return
        }
        let url = entry.url
        let name = entry.name
        Task { [weak self] in
            let reading = Task.detached(priority: .userInitiated) {
                try ProjectFileContent.read(at: url)
            }
            let isText = (try? await reading.value) != nil
            guard let self else { return }
            guard isText else {
                guard QLPreviewController.canPreview(url as NSURL) else {
                    presentNotice(title: "Unable to Open File", message: FileBrowserListing.openReason(for: url).errorDescription ?? "")
                    return
                }
                onPresent?(ProjectFilePreviewController(url: url))
                return
            }
            guard let editor = await FileEditorController.prepare(url: url, relativePath: name, line: nil) else {
                presentNotice(title: "Unable to Open File", message: String(localized: "The file could not be read."))
                return
            }
            let writeGuard = FileBrowserWriteGuard(url: url, policy: policy)
            editor.writeRefusal = { writeGuard.refusal() }
            editor.writeGuard = { writeGuard.refusal() }
            editor.onSaved = { [weak self] in
                writeGuard.didSave()
                self?.reload()
            }
            onPresent?(editor)
        }
    }

    private func copyPath(_ entry: FileBrowserEntry) {
        UIPasteboard.general.string = entry.url.path
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let entry = entry(at: indexPath) else { return }
        act(on: entry)
    }

    func tableView(_: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint) -> UIContextMenuConfiguration? {
        guard let entry = entry(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Open"), image: UIImage(systemName: entry.opensAsDirectory ? "folder" : "doc.text")) { [weak self] _ in
                    self?.act(on: entry)
                },
                UIAction(title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.copyPath(entry)
                },
            ])
        }
    }
}
