import Foundation

/// One area of Apelin's data folder, as Settings ▸ Storage lists it.
public enum StorageArea: String, Codable, CaseIterable, Sendable {
    /// `Builds/`: each project's build folders and `Builds/.build-cache/`.
    case builds
    /// `Temporary/`: a build's staging, the agent's scratches.
    case temporary
    /// `Exports/`: the files written for the app to share.
    case exports
    /// `Journal/` and the console's finished runs (`console/done`, `console/out`).
    case logs
    /// `backups/`: the copies taken before a protected edit replaces a file.
    case backups
    /// `Projects/`: every project with its files and its Git history.
    case projects
    /// `Chats/`: every conversation's record and event log.
    case chats
    /// `sessions/`: what an agent conversation resumes from.
    case sessions
    /// `SDKs/`: the imported iPhoneOS SDKs.
    case sdks
    /// `Environment/` and the installed toolchain payloads.
    case toolchains

    /// Whether the app may empty this one in place: the folders no model indexes.
    public var isPurgeable: Bool {
        switch self {
        case .builds, .temporary, .exports, .logs, .backups: true
        case .projects, .chats, .sessions, .sdks, .toolchains: false
        }
    }
}

/// One child of an area: a project by its folder name, a conversation by the
/// id its record is named with, or a folder under an area.
public struct StorageEntry: Codable, Sendable, Equatable {
    public var name: String
    public var bytes: Int64
    public var files: Int64

    public init(name: String, bytes: Int64, files: Int64) {
        self.name = name
        self.bytes = bytes
        self.files = files
    }
}

/// What one area costs, or why it could not be measured.
public struct StorageUsage: Codable, Sendable, Equatable {
    public var area: StorageArea
    public var bytes: Int64
    public var files: Int64
    public var entries: [StorageEntry]?
    public var failure: String?

    public init(area: StorageArea, bytes: Int64 = 0, files: Int64 = 0, entries: [StorageEntry]? = nil, failure: String? = nil) {
        self.area = area
        self.bytes = bytes
        self.files = files
        self.entries = entries
        self.failure = failure
    }
}

/// The device's free and total space.
public struct StorageDisk: Codable, Sendable, Equatable {
    public var available: Int64
    public var total: Int64

    public init(available: Int64, total: Int64) {
        self.available = available
        self.total = total
    }
}
