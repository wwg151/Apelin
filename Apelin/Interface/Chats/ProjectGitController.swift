import ApelinCore
import ApelinProtocol
import UIKit

final class ProjectGitController: FormTableController {
    private let projectID: String
    private let working: () -> Bool
    private let changed: () -> Void
    private var busy = false

    init(folder: String, working: @escaping () -> Bool, changed: @escaping () -> Void) {
        self.projectID = GitWorkspaceScope.id(folder)
        self.working = working
        self.changed = changed
        super.init()
        title = String(localized: "Git")
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "Close")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { [weak self] _ in
            self?.reload()
        })
        navigationItem.rightBarButtonItem?.accessibilityLabel = String(localized: "Reload")
        reload()
    }

    private func reload(mutate: (@MainActor (String) async throws -> Void)? = nil) {
        guard !busy else { return }
        if mutate != nil, working() {
            presentNotice(title: "Agent Is Working", message: "Your agent is working in this project. Try again when it finishes.")
            return
        }
        busy = true
        apply([FormSection("loading", rows: [.waiting("wait", text: String(localized: "Loading…"))])])
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false }
            do {
                if let mutate {
                    try await mutate(projectID)
                    changed()
                }
                let status = try await ApelinService.app.gitStatus(projectID: projectID, includeHistory: true)
                let branches = try? await ApelinService.app.gitBranches(projectID: projectID)
                render(status, branches)
            } catch {
                apply([FormSection("error", footer: error.localizedDescription, rows: [
                    .action("retry", title: String(localized: "Retry")) { [weak self] in self?.reload() },
                ])])
            }
        }
    }

    private func render(_ status: GitStatusResponse, _ branches: GitBranchListResponse?) {
        let current = status.branch ?? "HEAD"
        var sections = [FormSection("head", footer: status.head, rows: [
            .value("current", title: String(localized: "Branch"), detail: current, copyText: current),
        ])]
        for staged in [true, false] {
            let key = staged ? "index" : "worktree"
            let label = staged ? String(localized: "Staged Changes") : String(localized: "Unstaged Changes")
            let entries = status.entries.filter { staged ? ![" ", "?", "U", ""].contains($0.index) : ![" ", ""].contains($0.worktree) }
            guard !entries.isEmpty else { continue }
            var rows = entries.map { entry in
                FormRow.value(key + ":" + entry.path, title: entry.path, detail: staged ? entry.index : entry.worktree,
                              textLines: 0, accessory: .disclosureIndicator, onSelect: { [weak self] in
                    self?.preview(entry, staged: staged)
                })
            }
            if staged {
                rows.append(.action("commit", title: String(localized: "Commit changes")) { [weak self] in
                    self?.presentTextInput(title: "Commit changes", message: "Staged Changes", placeholder: "Commit changes", doneTitle: "Commit changes") { [weak self] text in
                        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !message.isEmpty else { return }
                        self?.reload { id in
                            let latest = try await ApelinService.app.gitStatus(projectID: id)
                            guard latest.head == status.head, latest.branch == status.branch, latest.entries == status.entries else {
                                throw NSError(domain: "Git", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "This file changed since it was opened.")])
                            }
                            _ = try await ApelinService.app.gitCommit(GitCommitRequest(projectID: id, message: message, all: false))
                        }
                    }
                })
            }
            sections.append(FormSection(key, header: label, rows: rows))
        }
        if let branches {
            var local = branches.branches.filter { $0 != current }.map { branchRow($0, remote: nil) }
            local.append(.action("create", title: String(localized: "New Branch…")) { [weak self] in
                self?.presentTextInput(title: "New Branch", message: "The branch starts from where the project is now. Changes you have not committed stay in the project.", placeholder: "Branch Name", doneTitle: "Create") { [weak self] name in
                    let branch = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !branch.isEmpty else { return }
                    self?.reload { id in
                        _ = try await ApelinService.app.gitSwitchBranch(GitBranchSwitchRequest(projectID: id, branch: branch, create: true))
                    }
                }
            })
            sections.append(FormSection("local", header: String(localized: "Branch"), rows: local))
            for remote in branches.remotes where !remote.branches.isEmpty {
                sections.append(FormSection("remote:" + remote.name, header: String(localized: "Remote Branches") + ": " + remote.name,
                                            rows: remote.branches.map { branchRow($0, remote: remote.name) }))
            }
        } else {
            sections.append(FormSection("unavailable", rows: [.value("missing", title: String(localized: "Branches Unavailable"))]))
        }
        if let history = status.history, !history.isEmpty {
            sections.append(FormSection("history", header: String(localized: "Git History"), rows: history.map { line in
                .value("commit:" + line.commit, title: line.subject, detail: line.commit, style: .subtitle,
                       textLines: 0, detailLines: 0, copyText: line.commit)
            }))
        }
        sections.append(FormSection("sync", header: String(localized: "Remote"), rows: [
            .action("fetch", title: String(localized: "Fetch")) { [weak self] in
                self?.reload { id in try await Self.follow(ApelinService.app.gitFetch(projectID: id)) }
            },
            .action("pull", title: String(localized: "Pull")) { [weak self] in
                self?.reload { id in try await Self.follow(ApelinService.app.gitPull(projectID: id)) }
            },
            .action("push", title: String(localized: "Push")) { [weak self] in
                self?.reload { id in try await Self.follow(ApelinService.app.gitPush(GitPushRequest(projectID: id))) }
            },
        ]))
        apply(sections)
    }

    private static func follow(_ handle: TaskHandle) async throws {
        for try await event in ApelinService.app.events(of: handle) where event.kind == TaskEvent.stateKind {
            guard let state = event.payload?["state"]?.stringValue.flatMap(TaskState.init(rawValue:)), state.isTerminal else { continue }
            if state == .succeeded { return }
            if let message = event.payload?["message"]?.stringValue ?? event.payload?["reason"]?.stringValue {
                throw NSError(domain: "Git", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            break
        }
        throw NSError(domain: "Git", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The task did not finish.")])
    }

    private func branchRow(_ name: String, remote: String?) -> FormRow {
        let label = remote.map { $0 + "/" + name } ?? name
        return .value("branch:" + (remote ?? "") + ":" + name, title: name, textLines: 0, onSelect: { [weak self] in
            let alert = UIAlertController(title: String(localized: "Branch"), message: label, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Switch Branch"), style: .default) { [weak self] _ in
                self?.reload { id in
                    _ = try await ApelinService.app.gitSwitchBranch(GitBranchSwitchRequest(projectID: id, branch: name, remote: remote))
                }
            })
            self?.present(alert, animated: true)
        })
    }

    private func preview(_ entry: GitStatusEntry, staged: Bool) {
        guard !busy else { return }
        busy = true
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false }
            do {
                let diff = try await ApelinService.app.gitDiff(projectID: projectID, path: entry.path, staged: staged).diff
                let text = NSAttributedString(string: diff.isEmpty ? entry.path : diff, attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: UIColor.label,
                ])
                let page = MonospacedTextViewController(title: entry.path, attributedText: text)
                if entry.index != "U" {
                    let title = staged ? String(localized: "Unstage changes") : String(localized: "Stage changes")
                    page.navigationItem.rightBarButtonItem = UIBarButtonItem(primaryAction: UIAction(title: title) { [weak self] _ in
                        self?.navigationController?.popViewController(animated: true)
                        self?.reload { id in
                            if staged { try await ApelinService.app.gitUnstage(projectID: id, paths: [entry.path]) }
                            else { try await ApelinService.app.gitStage(projectID: id, paths: [entry.path]) }
                        }
                    })
                }
                navigationController?.pushViewController(page, animated: true)
            } catch { presentNotice(title: "Git", message: error.localizedDescription) }
        }
    }
}
