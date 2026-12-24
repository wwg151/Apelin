internal import GitKit
import Foundation

public struct GitRemoteBranches: Sendable, Equatable {
    public var name: String
    public var branches: [String]

    public init(name: String, branches: [String]) {
        self.name = name
        self.branches = branches
    }
}

public struct GitBranchList: Sendable, Equatable {
    public var head: GitHead
    public var local: [String]
    /// What the last fetch of each remote brought, without its symbolic `HEAD`.
    public var remotes: [GitRemoteBranches]
}

/// Where a switch goes from and to, read before anything changes.
public struct GitSwitchPlan: Sendable, Equatable {
    public var branch: String
    public var commit: String
    public var head: GitHead
    /// The remote a new local branch follows; nil when the local branch is there already.
    public var tracking: String?
}

/// What a switch does with a file at the root of the project that Apelin keeps in its own way.
public enum GitSettlement: Sendable, Equatable {
    case asCheckout
    /// Leaves the folder's file alone, excluding it from git when the branch has none.
    case keep
    /// Puts these bytes in place of what the caller read in the folder and knows to be recorded in git;
    /// nil for no file. Anything else found there by then refuses the switch.
    case write(Data, over: Data?)
}

/// Branches of a chat's project (issue #121): every switch is a safe checkout that refuses, and names
/// the files, rather than lose what is not committed.
public extension GitRepository {
    /// The branches as issue #121's picker reads them: their names grouped by remote, without their commits.
    func branchList() throws -> GitBranchList {
        let remotes = try remotes().map(\.name)
        var local: [String] = []
        var remote: [String: [String]] = [:]
        try eachBranch { name, isLocal, _ in
            if isLocal {
                local.append(name)
            } else if let owner = remotes.filter({ name.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
                remote[owner, default: []].append(String(name.dropFirst(owner.count + 1)))
            }
        }
        return GitBranchList(head: head(), local: local.sorted(), remotes: remotes.compactMap { name in
            remote[name].map { GitRemoteBranches(name: name, branches: $0.sorted()) }
        })
    }

    /// The commits that local and remote-tracking branches are at.
    func branchTips() throws -> Set<String> {
        var tips: Set<String> = []
        try eachBranch { _, _, reference in
            if let id = git_reference_target(reference) {
                tips.insert(Self.hex(id))
            }
        }
        return tips
    }

    /// Switches to a local branch, or with `remote` to the local branch of the same name, which is made
    /// to follow the remote's when there is none. `settling` answers for root files by name.
    func switchBranch(to branch: String, remote: String? = nil, settling: (GitSwitchPlan) throws -> [String: GitSettlement] = { _ in [:] }) throws -> GitHead {
        try Self.checkBranchName(branch)
        if let remote {
            try withRemote(remote) { _ in }
        }
        let current = head()
        if current.branch == branch, remote == nil || current.commit != nil {
            try checkFollows(branch, remote)
            return current
        }
        let plan = try switchPlan(to: branch, remote: remote, from: current)
        try checkNothingUnderWay()
        try checkDetachedCommitsAreKept(current)
        let settlements = try settling(plan).filter { $0.value != .asCheckout }
        try checkUncommittedFilesSurvive(plan, settled: Set(settlements.keys))

        let ref = "refs/heads/" + branch
        if plan.tracking != nil {
            try checkBranchIsNew(branch)
        }
        // The new branch waits for the checkout: on an unborn HEAD of the same name it would become what the folder is compared with.
        let kept = try checkOut(plan, settlements)
        if let tracking = plan.tracking {
            try createReference(ref, target: oid(from: plan.commit, "read \(branch)"), force: false, log: "branch: Created from \(tracking)/\(branch)", "make the branch \(branch)")
        }
        try GitError.check(git_repository_set_head(pointer, ref), "point HEAD at \(branch)")
        if let tracking = plan.tracking {
            try setUpstream(branch: branch, remote: tracking)
        }
        try addExcludes(kept.map { "/" + $0 })
        return head()
    }

    /// Makes a branch where HEAD is and switches to it; the folder and the index stay as they are.
    func startBranch(_ branch: String) throws -> GitHead {
        try Self.checkBranchName(branch)
        try checkNothingUnderWay()
        let current = head()
        guard current.branch != branch else { throw GitError(.conflict, "there is a branch \(branch) already") }
        try checkBranchIsNew(branch)
        if let commit = current.commit {
            try createBranch(branch, at: commit)
        }
        try GitError.check(git_repository_set_head(pointer, "refs/heads/" + branch), "point HEAD at \(branch)")
        return head()
    }
}

// MARK: - Checks before a switch

private extension GitRepository {
    /// Leaves out the symbolic `HEAD` of a remote.
    func eachBranch(_ body: (_ name: String, _ isLocal: Bool, _ reference: OpaquePointer) -> Void) throws {
        try Self.withHandle({ git_branch_iterator_new($0, pointer, GIT_BRANCH_ALL) }, free: git_branch_iterator_free, "list the branches") { iterator in
            while true {
                var next: OpaquePointer?
                var type = GIT_BRANCH_LOCAL
                let code = git_branch_next(&next, &type, iterator)
                guard code != GIT_ITEROVER.rawValue else { return }
                try GitError.check(code, "list the branches")
                guard let reference = next else { return }
                defer { git_reference_free(reference) }
                guard type == GIT_BRANCH_LOCAL || git_reference_type(reference) != GIT_REFERENCE_SYMBOLIC else { continue }
                body(String(cString: git_reference_shorthand(reference)), type == GIT_BRANCH_LOCAL, reference)
            }
        }
    }

    func switchPlan(to branch: String, remote: String?, from head: GitHead) throws -> GitSwitchPlan {
        if let commit = commit(ofBranch: branch) {
            try checkFollows(branch, remote)
            guard !isCheckedOutElsewhere(branch) else {
                throw GitError(.conflict, "\(branch) is checked out in another folder of this repository")
            }
            return GitSwitchPlan(branch: branch, commit: commit, head: head)
        }
        guard let remote else { throw GitError(.notFound, "no branch \(branch)") }
        guard let target = refOID("refs/remotes/\(remote)/\(branch)") else {
            throw GitError(.notFound, "\(remote) has no branch \(branch): fetch it first")
        }
        return GitSwitchPlan(branch: branch, commit: Self.hex(of: target), head: head, tracking: remote)
    }

    /// A local branch stands for a remote's of the same name unless it follows another remote.
    @objc dynamic func checkFollows(_ branch: String, _ remote: String?) throws {
        guard let remote, let followed = localConfigValue("branch.\(branch).remote"), followed != remote, followed != "." else { return }
        throw GitError(.conflict, "the branch \(branch) here follows \(followed), not \(remote): rename it, or switch to it as it is")
    }

    @objc dynamic func isCheckedOutElsewhere(_ branch: String) -> Bool {
        var reference: OpaquePointer?
        defer { git_reference_free(reference) }
        return git_branch_lookup(&reference, pointer, branch, GIT_BRANCH_LOCAL) == 0
            && git_branch_is_head(reference) != 1 && git_branch_is_checked_out(reference) == 1
    }

    @objc dynamic func checkNothingUnderWay() throws {
        let unfinished: String? = switch git_repository_state_t(UInt32(bitPattern: git_repository_state(pointer))) {
        case GIT_REPOSITORY_STATE_NONE: nil
        case GIT_REPOSITORY_STATE_MERGE: "merge"
        case GIT_REPOSITORY_STATE_REVERT, GIT_REPOSITORY_STATE_REVERT_SEQUENCE: "revert"
        case GIT_REPOSITORY_STATE_CHERRYPICK, GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE: "cherry-pick"
        case GIT_REPOSITORY_STATE_BISECT: "bisect"
        default: "rebase"
        }
        guard let unfinished else { return }
        throw GitError(.conflict, "a \(unfinished) is under way: finish or abort it before switching branches")
    }

    /// Commits made on a detached HEAD are on no branch, so nothing would lead back to them.
    func checkDetachedCommitsAreKept(_ head: GitHead) throws {
        guard head.branch == nil, let commit = head.commit else { return }
        var id = try oid(from: commit, "read HEAD")
        var tips: [git_oid] = []
        try Self.withHandle({ git_reference_iterator_new($0, pointer) }, free: git_reference_iterator_free, "list the references") { iterator in
            var reference: OpaquePointer?
            while git_reference_next(&reference, iterator) == 0 {
                defer { git_reference_free(reference) }
                var peeled: OpaquePointer?
                defer { git_object_free(peeled) }
                if git_reference_peel(&peeled, reference, GIT_OBJECT_COMMIT) == 0, let tip = git_object_id(peeled) {
                    tips.append(tip.pointee)
                }
            }
        }
        let reachable = git_graph_reachable_from_any(pointer, &id, &tips, tips.count)
        try GitError.check(reachable, "find the branches that hold \(commit.prefix(7))")
        guard reachable == 0 else { return }
        throw GitError(.conflict, "HEAD is detached at \(commit.prefix(7)), which is on no branch and would be lost: make a branch for it first")
    }

    /// Names everything uncommitted the switch would touch before it changes anything. libgit2's safe checkout is
    /// not enough: it does not see a change that is in the index alone, and where a folder makes way for a file it
    /// removes the untracked files inside. The folder's copies of `settled` files are the caller's to answer for.
    func checkUncommittedFilesSurvive(_ plan: GitSwitchPlan, settled: Set<String>) throws {
        let items = try status()
        let unmerged = items.filter { $0.index == "U" }.map(\.path)
        guard unmerged.isEmpty else {
            throw GitError(.conflict, "these files have conflicts to resolve before switching branches: \(Self.briefList(unmerged))")
        }
        let target = try oid(from: plan.commit, "read \(plan.branch)")
        let kept = try Set(treeFiles(of: target))
        let changed = try changedFiles(from: plan.head.commit, to: plan.commit)
        let folders = Set(changed.flatMap(Self.folders(of:)))
        var lost = try Set(untrackedFilesReplaced(by: target)).subtracting(settled)
        for item in items where item.index != "?" {
            let path = item.path
            guard changed.contains(path) || folders.contains(path) || Self.folders(of: path).contains(where: changed.contains) else { continue }
            let isStaged = item.index != " "
            // A file the user deleted is no loss when the branch does not have it either.
            let isGoneFromBoth = item.worktree == "D" && !kept.contains(path) && !folders.contains(path)
            if isStaged || !settled.contains(path) && !isGoneFromBoth {
                lost.insert(path)
            }
        }
        guard lost.isEmpty else {
            throw GitError(.uncommitted, "switching to \(plan.branch) would overwrite changes that are not committed: \(Self.briefList(lost.sorted()))")
        }
    }

    @objc dynamic static func folders(of path: String) -> [String] {
        let components = path.split(separator: "/")
        return (1 ..< max(components.count, 1)).map { components.prefix($0).joined(separator: "/") }
    }

    func changedFiles(from old: String?, to new: String) throws -> Set<String> {
        func diff(_ base: OpaquePointer?) throws -> Set<String> {
            try withCommit(new) { commit in
                try withTree(of: commit) { tree in
                    try Self.withHandle({ git_diff_tree_to_tree($0, pointer, base, tree, nil) }, free: git_diff_free, "compare the branches") { diff in
                        var paths: Set<String> = []
                        for position in 0 ..< git_diff_num_deltas(diff) {
                            guard let delta = git_diff_get_delta(diff, position)?.pointee else { continue }
                            for path in [delta.old_file.path, delta.new_file.path] {
                                path.map { _ = paths.insert(String(cString: $0)) }
                            }
                        }
                        return paths
                    }
                }
            }
        }
        guard let old else { return try diff(nil) }
        return try withCommit(old) { try withTree(of: $0) { try diff($0) } }
    }

    @objc dynamic func checkBranchIsNew(_ branch: String) throws {
        let local = try branchList().local
        guard !local.contains(branch) else { throw GitError(.conflict, "there is a branch \(branch) already") }
        if let beside = local.first(where: { $0.hasPrefix(branch + "/") || branch.hasPrefix($0 + "/") }) {
            throw GitError(.conflict, "\(branch) cannot be made while there is a branch \(beside): one name cannot be the folder of the other")
        }
    }
}

// MARK: - The checkout

private extension GitRepository {
    /// Checks out the plan's commit. A settled file is written with the rest, from trees made for this
    /// checkout, so that the folder never holds the branch's own copy of it. Returns the files the branch
    /// does not have that stay in the folder.
    func checkOut(_ plan: GitSwitchPlan, _ settlements: [String: GitSettlement]) throws -> [String] {
        try withCommit(plan.commit, "read \(plan.branch)'s commit") { commit in
            try withTree(of: commit) { theirs in
                // A folder of that name on the branch is git's to refuse.
                let settled = settlements.filter { rootEntry($0.key, in: theirs)?.mode != GIT_FILEMODE_TREE.rawValue }
                guard !settled.isEmpty else {
                    try safeCheckout(plan) { git_checkout_tree(pointer, commit, &$0) }
                    return []
                }
                var written: [String: git_oid?] = [:]
                var replaced: [String: git_oid?] = [:]
                for (path, settlement) in settled {
                    if case let .write(bytes, over: known) = settlement {
                        try written.updateValue(blob(bytes), forKey: path)
                        try replaced.updateValue(known.map(blob), forKey: path)
                    } else {
                        written.updateValue(nil, forKey: path)
                        replaced.updateValue(nil, forKey: path)
                    }
                }
                let target = try tree(theirs, changing: written)
                let baseline = try withHeadTree(plan.head) { try tree($0, changing: replaced) }
                try withTree(target) { target in
                    try withTree(baseline) { baseline in
                        try safeCheckout(plan) {
                            $0.baseline = baseline
                            return git_checkout_tree(pointer, target, &$0)
                        }
                    }
                }
                return try withIndex { index in
                    var kept: [String] = []
                    for path in settled.keys.sorted() {
                        if let entry = rootEntry(path, in: theirs) {
                            try setIndexEntry(path, entry, in: index)
                        } else {
                            let code = git_index_remove(index, path, 0)
                            guard code == 0 || code == GIT_ENOTFOUND.rawValue else { throw GitError.last(code, "match the index") }
                            kept.append(path)
                        }
                    }
                    try GitError.check(git_index_write(index), "write the index")
                    return kept
                }
            }
        }
    }

    func safeCheckout(_ plan: GitSwitchPlan, _ body: (inout git_checkout_options) -> Int32) throws {
        let checkout = CheckoutRecord()
        let code = checkout.run(body)
        guard code != 0 else { return }
        let failure = checkout.failure(code, "switching to \(plan.branch)")
        throw failure.kind == .conflict ? GitError(.uncommitted, failure.message) : failure
    }

    func withHeadTree<T>(_ head: GitHead, _ body: (OpaquePointer?) throws -> T) throws -> T {
        guard let commit = head.commit else { return try body(nil) }
        return try withCommit(commit, "read HEAD") { try withTree(of: $0) { try body($0) } }
    }

    func rootEntry(_ name: String, in tree: OpaquePointer) -> (id: git_oid, mode: UInt32)? {
        guard let entry = git_tree_entry_byname(tree, name), let id = git_tree_entry_id(entry) else { return nil }
        return (id.pointee, git_tree_entry_filemode(entry).rawValue)
    }

    /// `source` with these root files replaced, or taken out where the blob is nil.
    func tree(_ source: OpaquePointer?, changing files: [String: git_oid?]) throws -> git_oid {
        try Self.withHandle({ git_treebuilder_new($0, pointer, source) }, free: git_treebuilder_free, "prepare the checkout") { builder in
            for (name, blob) in files {
                if var blob {
                    try GitError.check(git_treebuilder_insert(nil, builder, name, &blob, GIT_FILEMODE_BLOB), "prepare \(name)")
                } else if git_treebuilder_get(builder, name) != nil {
                    try GitError.check(git_treebuilder_remove(builder, name), "prepare \(name)")
                }
            }
            var id = git_oid()
            try GitError.check(git_treebuilder_write(&id, builder), "prepare the checkout")
            return id
        }
    }

    func blob(_ bytes: Data) throws -> git_oid {
        var id = git_oid()
        try bytes.withUnsafeBytes { buffer in
            try GitError.check(git_blob_create_from_buffer(&id, pointer, buffer.baseAddress, buffer.count), "prepare the checkout")
        }
        return id
    }

    /// Without the file's times and size, git compares the folder's copy the next time it looks.
    func setIndexEntry(_ path: String, _ source: (id: git_oid, mode: UInt32), in index: OpaquePointer) throws {
        var entry = git_index_entry()
        entry.id = source.id
        entry.mode = source.mode
        try path.withCString { name in
            entry.path = name
            try GitError.check(git_index_add(index, &entry), "match the index")
        }
    }
}


/// One branch, local or on a remote, as the branches page lists it.
public struct GitBranch: Sendable, Equatable {
    /// `main`, or `origin/main` for a remote-tracking one.
    public var name: String
    /// Whether it lives on a remote.
    public var isRemote: Bool
    /// The local branch's upstream, `origin/main`; nil when it tracks none.
    public var upstream: String?
    /// Commits the local branch has that its upstream lacks.
    public var ahead: Int
    /// Commits the upstream has that the local branch lacks.
    public var behind: Int
    /// Whether this is the branch HEAD is on.
    public var isCurrent: Bool
    /// The commit it points at.
    public var commit: String
    /// Its upstream is configured but no longer advertised (`[gone]`).
    public var isGone: Bool

    public init(
        name: String,
        isRemote: Bool,
        upstream: String? = nil,
        ahead: Int = 0,
        behind: Int = 0,
        isCurrent: Bool = false,
        commit: String,
        isGone: Bool = false,
    ) {
        self.name = name
        self.isRemote = isRemote
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.isCurrent = isCurrent
        self.commit = commit
        self.isGone = isGone
    }
}

/// One tag, with the commit it points at.
public struct GitTag: Sendable, Equatable {
    public var name: String
    /// Peeled when the tag is annotated.
    public var commit: String
    public var isAnnotated: Bool

    public init(name: String, commit: String, isAnnotated: Bool) {
        self.name = name
        self.commit = commit
        self.isAnnotated = isAnnotated
    }
}

/// Every ref of a repository, as one page reads them.
public struct GitBranches: Sendable, Equatable {
    public var local: [GitBranch]
    public var remote: [GitBranch]
    public var tags: [GitTag]
    /// The branch HEAD is on; nil on an unborn branch (`git init` with no
    /// commit) and on a detached HEAD.
    public var current: String?
    /// HEAD is on no branch.
    public var isDetached: Bool

    public init(
        local: [GitBranch] = [],
        remote: [GitBranch] = [],
        tags: [GitTag] = [],
        current: String? = nil,
        isDetached: Bool = false,
    ) {
        self.local = local
        self.remote = remote
        self.tags = tags
        self.current = current
        self.isDetached = isDetached
    }
}

/// How a local branch stands beside what it tracks.
public struct GitUpstream: Sendable, Equatable {
    /// `origin/main`, or a local branch's name when it tracks one of those.
    public var name: String
    /// Commits the local branch has that the upstream lacks.
    public var ahead: Int
    /// Commits the upstream has that the local branch lacks.
    public var behind: Int
    /// Configured, but the ref it names is gone.
    public var isGone: Bool

    public init(name: String, ahead: Int = 0, behind: Int = 0, isGone: Bool = false) {
        self.name = name
        self.ahead = ahead
        self.behind = behind
        self.isGone = isGone
    }
}

/// What a merge did to the checked-out branch.
public struct GitMergeResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Already contained; nothing moved.
        case upToDate
        /// The branch moved onto the other one; no commit was made.
        case fastForward
        /// A merge commit was made.
        case merged
        /// Conflicts are in the index and the merge is left in progress.
        case conflict
    }

    public var outcome: Outcome
    /// The paths that conflict, when `outcome` is `conflict`.
    public var conflicts: [String]
    /// The commit HEAD is at afterwards; nil when it did not move.
    public var commit: String?

    public init(outcome: Outcome, conflicts: [String] = [], commit: String? = nil) {
        self.outcome = outcome
        self.conflicts = conflicts
        self.commit = commit
    }
}

/// The repository's refs — branches, tags — and the two operations that move
/// one without a commit of its own: a merge and an abort. Every name is
/// checked before it reaches libgit2, and no path here ever leaves the work
/// tree.
public extension GitRepository {
    // MARK: Reading

    /// Every local and remote-tracking branch, and every tag. A local
    /// branch carries what it tracks and how far the two have drifted; a
    /// remote one carries its commit only, and is never `isCurrent`.
    func branches() throws -> GitBranches {
        let current = head()
        var local: [GitBranch] = []
        var remote: [GitBranch] = []
        var iterator: OpaquePointer?
        try GitError.check(git_branch_iterator_new(&iterator, pointer, GIT_BRANCH_ALL), "list the branches")
        if let iterator {
            defer { git_branch_iterator_free(iterator) }
            while true {
                var reference: OpaquePointer?
                var type = git_branch_t(rawValue: 0)
                let code = git_branch_next(&reference, &type, iterator)
                if code == GIT_ITEROVER.rawValue { break }
                if code == GIT_ENOTFOUND.rawValue { continue }
                try GitError.check(code, "read a branch")
                guard let reference else { continue }
                // A reference that vanishes mid-listing is one a concurrent
                // git call removed; it is not a change to list.
                defer { git_reference_free(reference) }
                var nameOut: UnsafePointer<CChar>?
                guard git_branch_name(&nameOut, reference) == 0, let nameOut,
                      let target = git_reference_target(reference)
                else { continue }
                let name = String(cString: nameOut)
                if type == GIT_BRANCH_REMOTE {
                    remote.append(GitBranch(name: name, isRemote: true, commit: Self.hex(target)))
                    continue
                }
                var branch = GitBranch(
                    name: name,
                    isRemote: false,
                    isCurrent: git_branch_is_head(reference) != 0,
                    commit: Self.hex(target),
                )
                if let upstream = try upstream(of: name) {
                    branch.upstream = upstream.name
                    branch.ahead = upstream.ahead
                    branch.behind = upstream.behind
                    branch.isGone = upstream.isGone
                }
                local.append(branch)
            }
        }
        return GitBranches(
            local: local.sorted { $0.name < $1.name },
            remote: remote.sorted { $0.name < $1.name },
            tags: try tags(),
            current: current.commit == nil ? nil : current.branch,
            isDetached: git_repository_head_detached(pointer) == 1,
        )
    }

    /// The branch `branch` tracks, from `branch.<name>.remote` and `.merge`,
    /// beside the commits the two have apart; nil when it tracks none.
    func upstream(of branch: String) throws -> GitUpstream? {
        try Self.checkBranchName(branch)
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        let code = git_branch_upstream_name(&buffer, pointer, "refs/heads/" + branch)
        if code == GIT_ENOTFOUND.rawValue { return nil }
        try GitError.check(code, "read what \(branch) tracks")
        guard let reference = buffer.ptr.map({ String(cString: $0) }) else { return nil }
        let name = Self.shortReference(reference)
        var target = git_oid()
        // Configured but never fetched, or deleted on the remote: there is
        // nothing to count against, and the row says `[gone]`.
        guard git_reference_name_to_id(&target, pointer, reference) == 0 else {
            return GitUpstream(name: name, isGone: true)
        }
        var ahead = 0
        var behind = 0
        if let local = commit(ofBranch: branch) {
            var localOID = git_oid()
            git_oid_fromstr(&localOID, local)
            var localAhead = 0
            var localBehind = 0
            if git_graph_ahead_behind(&localAhead, &localBehind, pointer, &localOID, &target) == 0 {
                ahead = localAhead
                behind = localBehind
            }
        }
        return GitUpstream(name: name, ahead: ahead, behind: behind)
    }

    /// Every tag, peeled to its commit. A tag that points at no commit at
    /// all — git allows one on a blob — is left out.
    func tags() throws -> [GitTag] {
        var names = git_strarray()
        try GitError.check(git_tag_list(&names, pointer), "list the tags")
        defer { git_strarray_dispose(&names) }
        var tags: [GitTag] = []
        for position in 0 ..< names.count {
            guard let raw = names.strings[position] else { continue }
            let name = String(cString: raw)
            guard let target = try tagTarget(name) else { continue }
            tags.append(GitTag(name: name, commit: target.commit, isAnnotated: target.isAnnotated))
        }
        return tags.sorted { $0.name < $1.name }
    }

    /// The commit `spec` names — a branch, a tag, a remote-tracking branch, a
    /// commit ID, HEAD — with an annotated tag peeled to what it points at.
    func commitID(_ spec: String) throws -> String {
        guard !spec.isEmpty, !spec.utf8.contains(0), !spec.hasPrefix("-") else {
            throw GitError(.invalid, "\(spec.debugDescription) is not a commit, a branch or a tag")
        }
        var object: OpaquePointer?
        let code = git_revparse_single(&object, pointer, spec)
        if code == GIT_ENOTFOUND.rawValue || (code == 0 && object == nil) {
            throw GitError(.notFound, "no commit, branch or tag \(spec.debugDescription)")
        }
        try GitError.check(code, "read \(spec)")
        guard let object else { throw GitError(.notFound, "no commit, branch or tag \(spec.debugDescription)") }
        defer { git_object_free(object) }
        var commit: OpaquePointer?
        // A path, or a tag of a blob, is no commit to move a branch to.
        guard git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit,
              let id = git_object_id(commit)
        else {
            throw GitError(.invalid, "\(spec.debugDescription) names no commit")
        }
        defer { git_object_free(commit) }
        return Self.hex(id)
    }

    // MARK: Writing

    /// Makes `name` at `startPoint` (nil: HEAD), and switches to it when
    /// `checkout`. Throws `conflict` when the name is taken, and `dirtyTree`
    /// when the switch would overwrite uncommitted changes.
    @discardableResult
    func createBranch(_ name: String, startPoint: String? = nil, checkout: Bool = false) throws -> String {
        try Self.checkBranchName(name)
        let target: String?
        if let startPoint {
            target = try commitID(startPoint)
        } else {
            target = head().commit
        }
        guard let target else {
            throw GitError(.invalid, "HEAD has no commit yet: name the commit \(name) starts at")
        }
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, target), "read \(target)")
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid), "read \(target)")
        guard let commit else { throw GitError(.notFound, "no commit \(target)") }
        defer { git_commit_free(commit) }
        var branch: OpaquePointer?
        try GitError.check(git_branch_create(&branch, pointer, name, commit, 0), "make the branch \(name)")
        git_reference_free(branch)
        if checkout {
            try self.checkoutBranch(name)
        }
        return name
    }

    /// Switches to a local branch. With `remote`, the local branch of that
    /// name is made from `<remote>/<name>` first — at its commit, tracking
    /// it — unless one of that name already exists, which keeps its commit.
    ///
    /// The work tree is checked out before HEAD moves, so a checkout the
    /// uncommitted changes are in the way of throws `dirtyTree` and leaves
    /// HEAD where it was.
    @discardableResult
    func checkoutBranch(_ name: String, remote: String? = nil) throws -> String {
        try Self.checkBranchName(name)
        guard let remote else {
            try switchToLocalBranch(name)
            return name
        }
        guard !remote.utf8.contains(0), !remote.hasPrefix("-") else {
            throw GitError(.invalid, "\(remote.debugDescription) is not a remote name")
        }
        var target = git_oid()
        guard git_reference_name_to_id(&target, pointer, "refs/remotes/\(remote)/\(name)") == 0 else {
            throw GitError(.notFound, "\(remote) has no branch \(name)")
        }
        if commit(ofBranch: name) != nil {
            try switchToLocalBranch(name)
            return name
        }
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &target), "read \(remote)/\(name)")
        guard let commit else { throw GitError(.notFound, "no commit on \(remote)/\(name)") }
        defer { git_commit_free(commit) }
        let checkout = CheckoutRecord()
        let code = checkout.run { options in git_checkout_tree(pointer, commit, &options) }
        guard code == 0 else { throw Self.refusedCheckout(checkout.failure(code, "switch to \(name)")) }
        var branch: OpaquePointer?
        try GitError.check(git_branch_create(&branch, pointer, name, commit, 0), "make the branch \(name)")
        defer { git_reference_free(branch) }
        try GitError.check(git_branch_set_upstream(branch, "\(remote)/\(name)"), "set \(name)'s upstream")
        try GitError.check(git_repository_set_head(pointer, "refs/heads/" + name), "point HEAD at \(name)")
        return name
    }

    /// Deletes a local branch. The checked-out one is refused: HEAD would
    /// name nothing.
    func deleteBranch(_ name: String) throws {
        try Self.checkBranchName(name)
        var reference: OpaquePointer?
        try GitError.check(git_branch_lookup(&reference, pointer, name, GIT_BRANCH_LOCAL), "read \(name)")
        guard let reference else { throw GitError(.notFound, "no branch \(name)") }
        defer { git_reference_free(reference) }
        guard git_branch_is_head(reference) == 0 else {
            throw GitError(.conflict, "\(name) is the checked-out branch: switch to another branch first")
        }
        try GitError.check(git_branch_delete(reference), "delete \(name)")
    }

    /// Deletes `name` on `remote`, as `git push <remote> --delete <name>`
    /// does, and takes away the remote-tracking branch the last fetch left.
    /// A remote that refuses throws `rejected`; one that asks for a sign-in,
    /// `authenticationFailed`.
    func deleteRemoteBranch(_ name: String, remote: String, credentials: GitCredentialLookup? = nil) throws {
        try Self.checkBranchName(name)
        let callbacks = RemoteCallbacks(credentials: credentials)
        var options = git_push_options()
        git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION))
        callbacks.install(&options.callbacks)
        // The empty source side is git's spelling of a deletion.
        let refspec = ":refs/heads/\(name)"
        let code = try withRemote(remote) { handle in
            withExtendedLifetime(callbacks) {
                Self.withStrings([refspec]) { refspecs in
                    var refspecs = refspecs
                    return git_remote_push(handle, &refspecs, &options)
                }
            }
        }
        if code == GIT_ENONFASTFORWARD.rawValue {
            throw GitError(.rejected, "\(remote) refused to delete \(name)")
        }
        guard code == 0 else { throw callbacks.failure(code, "delete \(name) on \(remote)") }
        if let rejected = callbacks.rejections.first {
            throw GitError(.rejected, "\(remote) refused to delete \(rejected.ref): \(rejected.status)")
        }
        // The deletion stands even when the stale tracking ref cannot be
        // taken away; it then shows as a branch whose upstream is gone.
        var tracking: OpaquePointer?
        if git_reference_lookup(&tracking, pointer, "refs/remotes/\(remote)/\(name)") == 0, let tracking {
            _ = git_reference_delete(tracking)
            git_reference_free(tracking)
        }
    }

    /// Renames a local branch, and moves its upstream configuration to the
    /// new name with it.
    @discardableResult
    func renameBranch(_ from: String, to: String) throws -> String {
        try Self.checkBranchName(from)
        try Self.checkBranchName(to)
        var reference: OpaquePointer?
        try GitError.check(git_branch_lookup(&reference, pointer, from, GIT_BRANCH_LOCAL), "read \(from)")
        guard let reference else { throw GitError(.notFound, "no branch \(from)") }
        defer { git_reference_free(reference) }
        let remote = localConfigValue("branch.\(from).remote")
        let merge = localConfigValue("branch.\(from).merge")
        var moved: OpaquePointer?
        try GitError.check(git_branch_move(&moved, reference, to, 0), "rename \(from) to \(to)")
        git_reference_free(moved)
        if let remote {
            try setLocalConfigValue(remote, for: "branch.\(to).remote")
        }
        if let merge {
            try setLocalConfigValue(merge, for: "branch.\(to).merge")
        }
        try dropLocalConfigValue("branch.\(from).remote")
        try dropLocalConfigValue("branch.\(from).merge")
        return to
    }

    // MARK: Merging

    /// Merges `branch` — a branch, a tag or a commit — into HEAD. A
    /// fast-forward unless `noFastForward` asks for a commit of its own;
    /// conflicts are left in the index and the work tree, the merge in
    /// progress, and answered with their paths.
    ///
    /// `author` writes the merge commit, and is only needed for one: a
    /// branch with no identity set still fast-forwards.
    func merge(_ branch: String, noFastForward: Bool = false, author: GitSignature? = nil) throws -> GitMergeResult {
        let theirsID = try commitID(branch)
        var theirsOID = git_oid()
        try GitError.check(git_oid_fromstr(&theirsOID, theirsID), "read \(branch)")
        var theirs: OpaquePointer?
        try GitError.check(git_commit_lookup(&theirs, pointer, &theirsOID), "read \(branch)")
        guard let theirs else { throw GitError(.notFound, "no commit \(branch)") }
        defer { git_commit_free(theirs) }

        var annotated: OpaquePointer?
        try GitError.check(git_annotated_commit_lookup(&annotated, pointer, &theirsOID), "read \(branch)")
        defer { git_annotated_commit_free(annotated) }
        var analysis = git_merge_analysis_t(rawValue: 0)
        var preference = git_merge_preference_t(rawValue: 0)
        var heads: [OpaquePointer?] = [annotated]
        try GitError.check(
            git_merge_analysis(&analysis, &preference, pointer, &heads, 1),
            "compare HEAD with \(branch)",
        )
        if analysis.rawValue & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 {
            return GitMergeResult(outcome: .upToDate)
        }

        let current = head()
        let canFastForward = analysis.rawValue
            & (GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue | GIT_MERGE_ANALYSIS_UNBORN.rawValue) != 0
        // An unborn HEAD has no commit to merge into, so even a no-fast-forward
        // merge is a fast-forward there, as it is in git.
        if canFastForward, !noFastForward || current.commit == nil {
            let checkout = CheckoutRecord()
            let code = checkout.run { options in git_checkout_tree(pointer, theirs, &options) }
            guard code == 0 else { throw Self.refusedCheckout(checkout.failure(code, "merge \(branch)")) }
            if let name = current.branch {
                var moved: OpaquePointer?
                if let from = current.commit {
                    var fromOID = git_oid()
                    try GitError.check(git_oid_fromstr(&fromOID, from), "read \(name)")
                    try GitError.check(
                        git_reference_create_matching(
                            &moved,
                            pointer,
                            "refs/heads/" + name,
                            &theirsOID,
                            1,
                            &fromOID,
                            "merge \(branch): fast-forward",
                        ),
                        "move \(name)",
                    )
                } else {
                    try GitError.check(
                        git_reference_create(&moved, pointer, "refs/heads/" + name, &theirsOID, 0, "merge \(branch)"),
                        "make \(name)",
                    )
                }
                git_reference_free(moved)
                try GitError.check(git_repository_set_head(pointer, "refs/heads/" + name), "point HEAD at \(name)")
            } else {
                try GitError.check(git_repository_set_head_detached(pointer, &theirsOID), "detach HEAD at \(theirsID)")
            }
            return GitMergeResult(outcome: .fastForward, commit: theirsID)
        }

        guard let author else {
            throw GitError(.invalid, "a merge commit needs an author: set one in Settings ▸ Git")
        }
        var signature: UnsafeMutablePointer<git_signature>?
        try GitError.check(git_signature_now(&signature, author.name, author.email), "make the signature")
        defer { git_signature_free(signature) }

        if canFastForward {
            // A no-fast-forward merge of a branch that could have moved the
            // branch without one: the merge's tree is theirs, and the commit
            // records both sides.
            let checkout = CheckoutRecord()
            let code = checkout.run { options in git_checkout_tree(pointer, theirs, &options) }
            guard code == 0 else { throw Self.refusedCheckout(checkout.failure(code, "merge \(branch)")) }
            return try mergeCommit(branch: branch, parents: [current.commit, theirsID], signature: signature)
        }

        let record = CheckoutRecord()
        var mergeOptions = git_merge_options()
        git_merge_options_init(&mergeOptions, UInt32(GIT_MERGE_OPTIONS_VERSION))
        mergeOptions.flags = GIT_MERGE_FIND_RENAMES.rawValue
        var theirHeads: [OpaquePointer?] = [annotated]
        let code = record.run { options in
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
                | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
                | GIT_CHECKOUT_DONT_OVERWRITE_IGNORED.rawValue
            return git_merge(pointer, &theirHeads, 1, &mergeOptions, &options)
        }
        guard code == 0 else { throw Self.refusedCheckout(record.failure(code, "merge \(branch)")) }

        var index: OpaquePointer?
        try GitError.check(git_repository_index(&index, pointer), "read the index")
        guard let index else { throw GitError(.failed, "the repository has no index") }
        defer { git_index_free(index) }
        if git_index_has_conflicts(index) == 1 {
            // git_merge wrote MERGE_HEAD and left the conflicts in the index
            // and the work tree: the reader resolves them and commits, or
            // aborts.
            return GitMergeResult(outcome: .conflict, conflicts: Self.conflictPaths(index))
        }
        return try mergeCommit(branch: branch, parents: [current.commit, theirsID], signature: signature)
    }

    /// Aborts a merge in progress: HEAD's commit back into the index and the
    /// work tree, the merge state cleared. With no merge in progress at all
    /// it is `invalid`.
    func abortMerge() throws {
        guard git_repository_state(pointer) == Int32(GIT_REPOSITORY_STATE_MERGE.rawValue) else {
            throw GitError(.invalid, "no merge is in progress")
        }
        guard let commit = head().commit else {
            git_repository_state_cleanup(pointer)
            throw GitError(.invalid, "HEAD has no commit to go back to")
        }
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, commit), "read HEAD")
        var object: OpaquePointer?
        try GitError.check(git_object_lookup(&object, pointer, &oid, GIT_OBJECT_COMMIT), "read HEAD")
        guard let object else { throw GitError(.notFound, "no commit \(commit)") }
        defer { git_object_free(object) }
        // `git merge --abort` takes the index and the work tree back to
        // HEAD; a local change the merge did not touch is dropped with it,
        // as it is in git.
        try GitError.check(git_reset(pointer, object, GIT_RESET_HARD, nil), "abort the merge")
        git_repository_state_cleanup(pointer)
    }

    // MARK: Tags

    /// Tags the commit `commit` names (nil: HEAD) with `name`. A message
    /// makes it annotated, with `author` as the tagger; without one it is a
    /// lightweight tag.
    @discardableResult
    func createTag(_ name: String, commit: String? = nil, message: String? = nil, author: GitSignature? = nil) throws -> String {
        guard !name.isEmpty, !name.utf8.contains(0), !name.hasPrefix("-") else {
            throw GitError(.invalid, "\(name.debugDescription) is not a tag name")
        }
        let target: String?
        if let commit {
            target = try commitID(commit)
        } else {
            target = head().commit
        }
        guard let target else { throw GitError(.invalid, "HEAD has no commit yet: name the commit to tag") }
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, target), "read \(target)")
        var object: OpaquePointer?
        try GitError.check(git_object_lookup(&object, pointer, &oid, GIT_OBJECT_COMMIT), "read \(target)")
        guard let object else { throw GitError(.notFound, "no commit \(target)") }
        defer { git_object_free(object) }
        var tagID = git_oid()
        if let message {
            guard let author else {
                throw GitError(.invalid, "an annotated tag needs a tagger: set an author in Settings ▸ Git")
            }
            var signature: UnsafeMutablePointer<git_signature>?
            try GitError.check(git_signature_now(&signature, author.name, author.email), "make the signature")
            defer { git_signature_free(signature) }
            try GitError.check(
                git_tag_create(&tagID, pointer, name, object, signature, message, 0),
                "make the tag \(name)",
            )
        } else {
            try GitError.check(
                git_tag_create_lightweight(&tagID, pointer, name, object, 0),
                "make the tag \(name)",
            )
        }
        return name
    }

    /// Deletes the tag `name`.
    func deleteTag(_ name: String) throws {
        guard !name.isEmpty, !name.utf8.contains(0), !name.hasPrefix("-") else {
            throw GitError(.invalid, "\(name.debugDescription) is not a tag name")
        }
        let code = git_tag_delete(pointer, name)
        if code == GIT_ENOTFOUND.rawValue {
            throw GitError(.notFound, "no tag \(name.debugDescription)")
        }
        try GitError.check(code, "delete the tag \(name)")
    }

    // MARK: Helpers

    /// Switches to a branch that has a commit, checking the work tree out
    /// over the old one before HEAD moves.
    private func switchToLocalBranch(_ name: String) throws {
        guard let target = commit(ofBranch: name) else {
            throw GitError(.notFound, "no branch \(name) with a commit")
        }
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, target), "read \(name)")
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid), "read \(name)")
        guard let commit else { throw GitError(.notFound, "no commit on \(name)") }
        defer { git_commit_free(commit) }
        let checkout = CheckoutRecord()
        let code = checkout.run { options in git_checkout_tree(pointer, commit, &options) }
        guard code == 0 else { throw Self.refusedCheckout(checkout.failure(code, "switch to \(name)")) }
        try GitError.check(git_repository_set_head(pointer, "refs/heads/" + name), "point HEAD at \(name)")
    }

    /// A checkout the uncommitted changes are in the way of, as the page's
    /// own refusal; anything else stands as libgit2 reported it.
    static func refusedCheckout(_ error: GitError) -> GitError {
        error.kind == .conflict ? GitError(.dirtyTree, error.message) : error
    }

    /// The paths an index holds conflicts for, each once.
    static func conflictPaths(_ index: OpaquePointer) -> [String] {
        var iterator: OpaquePointer?
        guard git_index_conflict_iterator_new(&iterator, index) == 0, let iterator else { return [] }
        defer { git_index_conflict_iterator_free(iterator) }
        var paths: [String] = []
        while true {
            var ancestor: UnsafePointer<git_index_entry>?
            var ours: UnsafePointer<git_index_entry>?
            var theirs: UnsafePointer<git_index_entry>?
            let code = git_index_conflict_next(&ancestor, &ours, &theirs, iterator)
            if code == GIT_ITEROVER.rawValue { break }
            guard code == 0 else { break }
            guard let path = (theirs ?? ours ?? ancestor)?.pointee.path else { continue }
            let text = String(cString: path)
            if paths.last != text {
                paths.append(text)
            }
        }
        return paths
    }

    /// The merge commit on HEAD's branch, with the two parents, the index as
    /// the merge left it, and the message git writes for a merge of `branch`.
    private func mergeCommit(
        branch: String,
        parents: [String?],
        signature: UnsafeMutablePointer<git_signature>?,
    ) throws -> GitMergeResult {
        var index: OpaquePointer?
        try GitError.check(git_repository_index(&index, pointer), "read the index")
        guard let index else { throw GitError(.failed, "the repository has no index") }
        defer { git_index_free(index) }
        var treeID = git_oid()
        try GitError.check(git_index_write_tree(&treeID, index), "write the merge's tree")
        var tree: OpaquePointer?
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID), "read the merge's tree")
        guard let tree else { throw GitError(.failed, "the merge has no tree") }
        defer { git_tree_free(tree) }
        var parentObjects: [OpaquePointer?] = []
        let present = parents.compactMap(\.self)
        for parent in present {
            var oid = git_oid()
            try GitError.check(git_oid_fromstr(&oid, parent), "read \(parent)")
            var object: OpaquePointer?
            try GitError.check(git_commit_lookup(&object, pointer, &oid), "read \(parent)")
            parentObjects.append(object)
        }
        defer { parentObjects.forEach { git_commit_free($0) } }
        guard parentObjects.count >= 2 else {
            throw GitError(.invalid, "a merge commit needs both commits")
        }
        var commitID = git_oid()
        let message = "Merge branch '\(branch)'\n"
        let code = parentObjects.withUnsafeMutableBufferPointer { buffer in
            git_commit_create(
                &commitID,
                pointer,
                "HEAD",
                signature,
                signature,
                nil,
                message,
                tree,
                buffer.count,
                buffer.baseAddress,
            )
        }
        try GitError.check(code, "commit the merge")
        git_repository_state_cleanup(pointer)
        return GitMergeResult(outcome: .merged, commit: Self.hex(&commitID))
    }

    /// The tag `name` a repository holds: its commit and whether it is
    /// annotated. Nil for a tag that points at no commit.
    private func tagTarget(_ name: String) throws -> (commit: String, isAnnotated: Bool)? {
        var reference: OpaquePointer?
        let code = git_reference_lookup(&reference, pointer, "refs/tags/" + name)
        if code == GIT_ENOTFOUND.rawValue { return nil }
        try GitError.check(code, "read the tag \(name)")
        guard let reference else { return nil }
        defer { git_reference_free(reference) }
        var annotation: OpaquePointer?
        let isAnnotated = git_reference_peel(&annotation, reference, GIT_OBJECT_TAG) == 0
        git_object_free(annotation)
        var commit: OpaquePointer?
        guard git_reference_peel(&commit, reference, GIT_OBJECT_COMMIT) == 0, let commit,
              let id = git_object_id(commit)
        else { return nil }
        defer { git_object_free(commit) }
        return (Self.hex(id), isAnnotated)
    }

    /// `reference` without the namespace it lives in: `origin/main` for a
    /// remote-tracking one, a local branch's own name for one it tracks
    /// locally.
    static func shortReference(_ reference: String) -> String {
        for prefix in ["refs/remotes/", "refs/heads/"] where reference.hasPrefix(prefix) {
            return String(reference.dropFirst(prefix.count))
        }
        return reference
    }

    /// Drops `key` from the repository's own configuration; one that is not
    /// there is no error.
    private func dropLocalConfigValue(_ key: String) throws {
        guard !key.utf8.contains(0) else { throw GitError(.invalid, "bad configuration key") }
        var config: OpaquePointer?
        try GitError.check(git_repository_config(&config, pointer), "read the configuration")
        defer { git_config_free(config) }
        var local: OpaquePointer?
        try GitError.check(
            git_config_open_level(&local, config, GIT_CONFIG_LEVEL_LOCAL),
            "read the local configuration",
        )
        guard let local else { return }
        defer { git_config_free(local) }
        let code = git_config_delete_entry(local, key)
        if code != 0, code != GIT_ENOTFOUND.rawValue {
            throw GitError.last(code, "drop \(key)")
        }
    }
}
