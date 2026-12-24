import Foundation

/// One thing the agent means to do, as the composer's todo banner lists it.
public struct TodoRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// What is to be done, in the agent's words.
    public var title: String
    /// Where it stands. A list is worked through in order, so this is what the
    /// banner draws a row by.
    public var status: TodoStatus
    /// The conversation the item belongs to: a list is per chat.
    public var sessionID: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        status: TodoStatus,
        sessionID: String,
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.sessionID = sessionID
    }
}

public enum TodoStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case inProgress
    case completed
    /// Tried and abandoned, kept so the reader can see what was ruled out.
    case blocked

    public var isOpen: Bool {
        self == .pending || self == .inProgress
    }
}

/// One conversation's list, as it stands.
public struct TodoList: Codable, Equatable, Sendable {
    public var items: [TodoRecord]

    public init(items: [TodoRecord] = []) {
        self.items = items
    }

    public var open: [TodoRecord] { items.filter { $0.status.isOpen } }
    public var completed: [TodoRecord] { items.filter { $0.status == .completed } }

    /// How far along the list is, 0 ... 1. Nil when nothing can be counted —
    /// everything blocked — which the banner draws as no bar at all.
    public var fraction: Double? {
        let counted = items.filter { $0.status != .blocked }
        guard !counted.isEmpty else { return nil }
        return Double(counted.filter { $0.status == .completed }.count) / Double(counted.count)
    }
}

public enum TodoStoreError: Error, Equatable, LocalizedError {
    case tooManyItems
    case titleTooLong
    case unknownItem(String)

    public var errorDescription: String? {
        switch self {
        case .tooManyItems: "A list holds at most \(TodoStore.maximumItems) items."
        case .titleTooLong: "An item's title is at most \(TodoStore.maximumTitleLength) characters."
        case let .unknownItem(id): "No item has the id \(id)."
        }
    }
}

/// Every conversation's list, in one file under the app's data root.
///
/// A file beside the conversations rather than a field on one: the agent writes
/// it through a tool and the app reads it to draw the banner, and both already
/// share this folder. One file for all lists keeps a conversation's list from
/// being written over by a second one running at the same time — the read and
/// the write of a single list both happen inside one load-and-save.
///
/// One unreadable list or item never costs the others: each conversation's
/// entry is decoded on its own, and what does not read is written back as it
/// was (`PreservedList`, `JSONValue`). A file that is not this format at all
/// is renamed aside before a later write makes a fresh one.
public struct TodoStore: Sendable {
    public static let maximumItems = 100
    public static let maximumTitleLength = 240

    private let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var file: URL {
        root.appendingPathComponent("Todos.json")
    }

    /// What was saved for one conversation: its readable items and the raw
    /// items that did not decode, kept in their place for write-back.
    private struct StoredList: Codable {
        var items: PreservedList<TodoRecord>

        private enum CodingKeys: String, CodingKey {
            case items
        }

        init(items: PreservedList<TodoRecord>) {
            self.items = items
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            items = try container.decode(PreservedList<TodoRecord>.self, forKey: .items)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(items, forKey: .items)
        }
    }

    private struct Contents: Codable {
        var lists: [String: StoredList]
        /// Conversations whose whole list entry did not decode, kept byte for
        /// byte as JSON so another conversation's write preserves them.
        var unreadableLists: [String: JSONValue]

        private enum CodingKeys: String, CodingKey {
            case lists
            case unreadable
        }

        init(lists: [String: StoredList] = [:], unreadableLists: [String: JSONValue] = [:]) {
            self.lists = lists
            self.unreadableLists = unreadableLists
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let raw = try container.decode([String: JSONValue].self, forKey: .lists)
            var lists: [String: StoredList] = [:]
            var unreadable: [String: JSONValue] = [:]
            let json = JSONEncoder(), reader = JSONDecoder()
            for (sessionID, value) in raw {
                if let data = try? json.encode(value),
                   let stored = try? reader.decode(StoredList.self, from: data)
                {
                    lists[sessionID] = stored
                } else {
                    unreadable[sessionID] = value
                }
            }
            if let saved = try? container.decode([String: JSONValue].self, forKey: .unreadable) {
                for (sessionID, value) in saved where lists[sessionID] == nil && unreadable[sessionID] == nil {
                    unreadable[sessionID] = value
                }
            }
            self.lists = lists
            unreadableLists = unreadable
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(lists, forKey: .lists)
            if !unreadableLists.isEmpty {
                try container.encode(unreadableLists, forKey: .unreadable)
            }
        }
    }

    /// `sessionID`'s list; empty when it has none yet or the file will not
    /// read. A banner with no list and a banner that cannot read one draw the
    /// same way, and the next write makes the file right again.
    public func list(for sessionID: String) -> TodoList {
        (try? readList(for: sessionID)) ?? TodoList()
    }

    /// Reads a list without hiding I/O or decoding errors from a cache.
    public func readList(for sessionID: String) throws -> TodoList {
        let contents = try read()
        guard contents.unreadableLists[sessionID] == nil else {
            throw CocoaError(.coderReadCorrupt)
        }
        return TodoList(items: contents.lists[sessionID]?.items.items ?? [])
    }

    /// Read one consistent snapshot. Missing keys in the result are corrupt lists, not empty ones.
    public func snapshot(for sessions: Set<String>) throws -> [String: TodoList] {
        guard !sessions.isEmpty else { return [:] }
        let contents = try read()
        var result: [String: TodoList] = [:]
        for id in sessions where contents.unreadableLists[id] == nil {
            result[id] = TodoList(items: contents.lists[id]?.items.items ?? [])
        }
        return result
    }

    /// Replaces `sessionID`'s list.
    public func write(_ list: TodoList, for sessionID: String) throws {
        guard list.items.count <= Self.maximumItems else { throw TodoStoreError.tooManyItems }
        for item in list.items where item.title.count > Self.maximumTitleLength {
            throw TodoStoreError.titleTooLong
        }
        var contents = try mutableContents()
        // Items in this conversation's own list that did not read stay beside
        // the new ones rather than being dropped by the write.
        let unreadable = contents.lists[sessionID]?.items.unreadable ?? []
        contents.unreadableLists.removeValue(forKey: sessionID)
        contents.lists[sessionID] = StoredList(items: PreservedList(list.items, unreadable: unreadable))
        try save(contents)
    }

    /// Puts `items` in place of what `sessionID` had: the whole list, as the
    /// agent thinks of it now. Ids it did not name are gone.
    public func replace(_ items: [TodoRecord], for sessionID: String) throws {
        try write(TodoList(items: items), for: sessionID)
    }

    /// Takes `sessionID`'s list away, for a conversation that is going.
    public func remove(for sessionID: String) throws {
        var contents = try mutableContents()
        let hadStored = contents.lists.removeValue(forKey: sessionID) != nil
        let hadUnreadable = contents.unreadableLists.removeValue(forKey: sessionID) != nil
        guard hadStored || hadUnreadable else { return }
        try save(contents)
    }

    private func read() throws -> Contents {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Contents()
        }
        return try JSONDecoder().decode(Contents.self, from: data)
    }

    /// The file as it can be added to. A file that will not decode is renamed
    /// aside, never overwritten, so what was in it can still be recovered.
    private func mutableContents() throws -> Contents {
        do {
            return try read()
        } catch {
            guard FileManager.default.fileExists(atPath: file.path) else {
                return Contents()
            }
            guard UnreadableFile.setAside(file) != nil else {
                throw error
            }
            return Contents()
        }
    }

    private func save(_ contents: Contents) throws {
        let data = try JSONEncoder().encode(contents)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Written whole, in one call: the file is small, and a half-written one
        // would drop every item the agent had already put there.
        try data.write(to: file, options: .atomic)
    }
}
