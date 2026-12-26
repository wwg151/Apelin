import ApelinProtocol
import Darwin
import Foundation

/// Value owned exclusively by AgentSession. No suspension between deciding a
/// transition, writing it and making it visible to the next actor invocation.
struct PendingQueue: Sendable {
    struct Selection: Codable, Sendable, Equatable {
        var provider: ProviderConfiguration
        var group: AgentModelGroup?
        var thinking: String
        var tier: String?
        var limits: AgentModelLimits?

        // Credential store IDs differ from the protocol names. Preserve the
        // account slot and compatible endpoint when a child chat inherits it.
        var wireProvider: AgentProvider? {
            if let member = group?.members.first { return member.provider }
            guard let id = provider.storeID else { return nil }
            if let n = CredentialProviderID.endpointNumber(id) { return .openAICompatibleEndpoint(n) }
            let base = AgentAccountID.base(of: id)
            guard let primary = AgentProvider.allCases.first(where: { $0.storeID == base }) else { return nil }
            if let n = AgentAccountID.number(of: id) { return .account(primary, n) }
            return primary
        }
    }

    struct Entry: Codable, Sendable {
        var id: UUID
        var text: String
        var files: [WorkflowFile]
        var source: String?
        var senderPrefix: String?
        var selection: Selection
        var runMode: AgentRunMode
        var editing = false
        // Retain the original position until the user event is durable. A
        // crash or a steer that never reaches messageStart can undo the claim.
        var handoff = false

        var item: AgentQueueItem {
            AgentQueueItem(id: id, text: text, attachments: files.map(\.attachment), editing: editing, source: source)
        }
    }

    struct State: Codable, Sendable {
        var messages: [Entry] = []
        var paused = false
        var deleted: Set<UUID> = []

        var snapshot: AgentQueueSnapshot {
            let visible = messages.filter { !$0.handoff }.map(\.item)
            return AgentQueueSnapshot(messages: visible, paused: paused && !visible.isEmpty)
        }

        func index(_ id: UUID?) throws -> Int {
            guard let id, let index = messages.firstIndex(where: { $0.id == id && !$0.handoff }) else {
                throw ApelinError(.conflict, "Message no longer queued / 消息已不在等待队列中")
            }
            return index
        }

        private static let editConflict = ApelinError(.conflict, "Queue edit changed / 队列编辑状态已变化")

        mutating func manage(_ request: AgentQueueRequest) throws {
            switch request.action {
            case .reorder:
                let indices = messages.indices.filter { !messages[$0].handoff }
                let current = Dictionary(uniqueKeysWithValues: indices.map { (messages[$0].id, messages[$0]) })
                guard let order = request.order, order.count == current.count, Set(order) == Set(current.keys) else {
                    throw ApelinError(.conflict, "Queue changed; refresh and retry / 队列已变化，请刷新后重试")
                }
                for (index, id) in zip(indices, order) {
                    if let entry = current[id] { messages[index] = entry }
                }
            case .resume where request.messageID == nil:
                paused = false
            case .resume:
                let i = try index(request.messageID)
                guard messages[i].editing else { throw Self.editConflict }
                messages[i].editing = false
            case .hold:
                let i = try index(request.messageID)
                guard !messages.contains(where: { $0.editing && $0.id != request.messageID }) else { throw Self.editConflict }
                messages[i].editing = true
            case .edit:
                let i = try index(request.messageID)
                guard messages[i].editing else { throw Self.editConflict }
                guard let text = request.text, !messages[i].files.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ApelinError(.badRequest, "Empty message / 消息不能为空")
                }
                guard text.count <= 200_000 else {
                    throw ApelinError(.badRequest, "Message cannot exceed 200,000 characters / 消息不能超过 200000 个字符")
                }
                messages[i].text = text
                messages[i].editing = false
            case .delete:
                let i = try index(request.messageID)
                let removed = messages.remove(at: i)
                deleted.insert(removed.id)
            case .steer:
                let i = try index(request.messageID)
                guard !messages[i].editing else {
                    throw ApelinError(.conflict, "Finish editing first / 请先完成编辑")
                }
                messages[i].handoff = true
            }
        }
    }

    private let file: URL
    private var original: Data?
    private(set) var state: State
    var hasFile: Bool { original != nil }

    init(directory: URL, delivered: Set<UUID>) throws {
        let root = try ScopedRoot(directory)
        let file = URL(fileURLWithPath: root.path).appendingPathComponent("pending.json")
        self.file = file
        original = try Self.read(file)
        guard let original else { state = State(); return }
        guard let saved = try? JSONDecoder().decode(State.self, from: original),
              Set(saved.messages.map(\.id)).count == saved.messages.count,
              saved.deleted.isDisjoint(with: saved.messages.map(\.id)) else {
            throw SessionStoreError.corrupt("pending.json")
        }
        state = saved
        // A complete userMessage in events.jsonl is the commit point, even
        // when the process died before the matching queue write.
        if !saved.messages.isEmpty {
            try update { next in
                next.messages.removeAll { delivered.contains($0.id) }
                for i in next.messages.indices {
                    next.messages[i].handoff = false
                    next.messages[i].editing = false
                }
                next.paused = !next.messages.isEmpty
            }
        }
    }

    private static func read(_ file: URL) throws -> Data? {
        var info = stat()
        if lstat(file.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw SessionStoreError.io("could not inspect pending.json")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw SessionStoreError.io("pending.json is not a regular file") }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SessionStoreError.io("could not read pending.json") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return try handle.readToEnd() ?? Data()
    }

    mutating func update(_ change: (inout State) throws -> Void) throws {
        var next = state
        try change(&next)
        if next.messages.isEmpty { next.paused = false }
        guard Set(next.messages.map(\.id)).count == next.messages.count,
              next.deleted.isDisjoint(with: next.messages.map(\.id)) else {
            throw SessionStoreError.corrupt("duplicate pending message")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(next)
        // Never clobber an unreadable file or another writer's revision.
        guard try Self.read(file) == original else { throw SessionStoreError.io("pending.json changed") }
        if data != original {
            let temporary = file.deletingLastPathComponent().appendingPathComponent(".pending.json.\(UUID().uuidString)")
            let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw SessionStoreError.io("could not create pending.json") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
                guard rename(temporary.path, file.path) == 0 else { throw SessionStoreError.io("could not replace pending.json") }
            } catch {
                try? handle.close()
                unlink(temporary.path)
                throw error
            }
            original = data
        }
        state = next
    }
}
