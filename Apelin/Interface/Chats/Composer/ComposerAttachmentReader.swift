import ApelinCore
import ApelinProtocol
import Darwin
import Foundation
import os

/// Why a file handed over by a picker, drop or provider was not attached.
enum AttachmentReadError: String, Error, Equatable, Sendable, LocalizedError {
    case directory
    case tooLarge
    case permissionDenied
    case downloadFailed
    case unreadable

    var errorDescription: String? {
        switch self {
        case .directory: return String(localized: "Folders cannot be attached. Choose a file instead.")
        case .tooLarge: return String(localized: "Choose a file smaller than 32 MB.")
        case .permissionDenied: return String(localized: "Apelin does not have permission to read this file. Allow access and try again.")
        case .downloadFailed: return String(localized: "The file could not be downloaded from its storage location. Make it available on this device, then try again.")
        case .unreadable: return String(localized: "The selected file could not be read.")
        }
    }

    var message: String { errorDescription ?? String(localized: "The selected file could not be read.") }
}

/// One file of a multi-file import that was left out, named as the picker showed it.
struct AttachmentImportFailure: Equatable, Sendable {
    var name: String
    var reason: AttachmentReadError

    var message: String { reason.message }
}

/// A file the system handed over, with the original filename as display metadata.
struct AttachmentImportRequest: Sendable {
    var url: URL
    var name: String
    var securityScoped: Bool
    var coordinated: Bool

    init(url: URL, name: String? = nil, securityScoped: Bool = false, coordinated: Bool = true) {
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.securityScoped = securityScoped
        self.coordinated = coordinated
    }
}

struct AttachmentImportOutcome: Sendable {
    var attachments: [ComposerAttachment] = []
    var failures: [AttachmentImportFailure] = []
}

/// Reads files from a URL the system delivered. The URL stays the handle:
/// iCloud and third-party providers materialize a file only inside its security
/// scope and inside `NSFileCoordinator`'s read access, so resolving a bare path
/// first fails before their bytes can be downloaded.
enum AttachmentFileReader {
    private static let log = Logger(subsystem: "wiki.qaq.apelin", category: "AttachmentImport")

    /// Reads off the main thread for a picker, keeping the URL's security scope for the read.
    static func read(at url: URL, name: String, limit: Int, securityScoped: Bool, coordinated: Bool = true) async throws -> ComposerAttachment {
        try await Task.detached(priority: .userInitiated) {
            try readSynchronously(at: url, name: name, limit: limit, securityScoped: securityScoped, coordinated: coordinated)
        }.value
    }

    /// Reads a batch of picked files: each success is kept, and each failure is named for the summary.
    static func readBatch(_ requests: [AttachmentImportRequest], limit: Int) async -> AttachmentImportOutcome {
        var outcome = AttachmentImportOutcome()
        for request in requests {
            do {
                let attachment = try await read(at: request.url, name: request.name, limit: limit, securityScoped: request.securityScoped, coordinated: request.coordinated)
                outcome.attachments.append(attachment)
            } catch {
                outcome.failures.append(.init(name: request.name, reason: failure(error)))
            }
        }
        return outcome
    }

    /// Blocking form for callbacks whose temporary URL lives only until they return.
    static func readSynchronously(
        at url: URL,
        name: String,
        limit: Int,
        securityScoped: Bool,
        coordinated: Bool = true,
    ) throws -> ComposerAttachment {
        do {
            let scoped = securityScoped && url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            try rejectDirectory(at: url)
            if coordinated {
                return try coordinatedRead(at: url) { local in
                    try readDelivered(at: local, name: name, limit: limit)
                }
            }
            return try readDelivered(at: url, name: name, limit: limit)
        } catch {
            let reason = failure(error, coordinated: coordinated)
            logFailure(reason, error: error, coordinated: coordinated, securityScoped: securityScoped)
            throw reason
        }
    }

    /// Reads a file the system already delivered to a local URL in a coordinated read
    /// or a staged copy: regular file, bounded bytes, original name and exact data.
    static func readDelivered(at url: URL, name: String, limit: Int) throws -> ComposerAttachment {
        guard limit >= 0 else { throw AttachmentReadError.unreadable }
        let path = url.path
        guard !path.isEmpty, !CanonicalPath.containsNUL(path) else { throw AttachmentReadError.unreadable }
        var info = stat()
        guard stat(path, &info) == 0 else { throw failure(posix: errno) }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFDIR { throw AttachmentReadError.directory }
        guard kind == S_IFREG else { throw AttachmentReadError.unreadable }
        guard info.st_size <= off_t(limit) else { throw AttachmentReadError.tooLarge }

        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw failure(posix: errno) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0 else { throw failure(posix: errno) }
        let openedKind = opened.st_mode & S_IFMT
        if openedKind == S_IFDIR { throw AttachmentReadError.directory }
        guard openedKind == S_IFREG else { throw AttachmentReadError.unreadable }
        guard opened.st_size <= off_t(limit) else { throw AttachmentReadError.tooLarge }

        var data = Data()
        if opened.st_size > 0, limit > 0 {
            data.reserveCapacity(Int(min(opened.st_size, off_t(limit))))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var remaining = limit < Int.max ? limit + 1 : limit
        var failureCode: Int32 = 0
        while remaining > 0 {
            let want = min(buffer.count, remaining)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(fd, bytes.baseAddress, want)
            }
            if count < 0 {
                if errno == EINTR { continue }
                failureCode = errno
                break
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0 ..< count])
            remaining -= count
        }
        if failureCode != 0 { throw failure(posix: failureCode) }
        guard data.count <= limit else { throw AttachmentReadError.tooLarge }

        if ComposerAttachment.verifiedImageMIMEType(data) != nil {
            return ComposerAttachment(name: name, data: data, isImage: true)
        }
        return .document(name: name, data: data)
    }

    /// Copies a picked or dropped video into a folder of its own, keeping its
    /// original filename and reading it through the same scope and coordination.
    static func copySynchronously(from url: URL, into folder: URL, securityScoped: Bool = false, coordinated: Bool = true) throws -> URL {
        do {
            let scoped = securityScoped && url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            try rejectDirectory(at: url)
            func copyDelivered(_ source: URL) throws -> URL {
                let name = url.lastPathComponent
                guard !name.isEmpty, name != ".", name != "..", !CanonicalPath.containsNUL(name) else {
                    throw AttachmentReadError.unreadable
                }
                let path = source.path
                guard !path.isEmpty, !CanonicalPath.containsNUL(path) else { throw AttachmentReadError.unreadable }
                var info = stat()
                guard stat(path, &info) == 0 else { throw failure(posix: errno) }
                let kind = info.st_mode & S_IFMT
                if kind == S_IFDIR { throw AttachmentReadError.directory }
                guard kind == S_IFREG else { throw AttachmentReadError.unreadable }
                let own = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                let copy = own.appendingPathComponent(name)
                do {
                    try FileManager.default.copyItem(at: source, to: copy)
                } catch {
                    try? FileManager.default.removeItem(at: own)
                    throw failure(error)
                }
                return copy
            }
            if coordinated { return try coordinatedRead(at: url, copyDelivered) }
            guard url.isFileURL else { throw AttachmentReadError.unreadable }
            return try copyDelivered(url)
        } catch {
            let reason = failure(error, coordinated: coordinated)
            logFailure(reason, error: error, coordinated: coordinated, securityScoped: securityScoped)
            throw reason
        }
    }

    /// A folder is refused from the URL's own metadata before any read; an
    /// undownloaded cloud file is not a folder and continues to coordination.
    private static func rejectDirectory(at url: URL) throws {
        guard url.isFileURL else { return }
        let path = url.path
        guard !path.isEmpty, !CanonicalPath.containsNUL(path) else { return }
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        if info.st_mode & S_IFMT == S_IFDIR { throw AttachmentReadError.directory }
    }

    /// One failed file per line, as the notice shows the batch.
    static func summary(of failures: [AttachmentImportFailure]) -> String {
        failures.map { "“\($0.name)”: \($0.message)" }.joined(separator: "\n")
    }

    /// The read runs on the coordinator's own access to the system's URL; the
    /// accessor receives the URL to read, never a path rebuilt from realpath.
    private static func coordinatedRead<T>(at url: URL, _ body: (URL) throws -> T) throws -> T {
        guard url.isFileURL else { throw AttachmentReadError.unreadable }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { local in
            result = Result { try body(local) }
        }
        if let result { return try result.get() }
        if let coordinationError { throw coordinationError }
        throw AttachmentReadError.unreadable
    }

    /// Categorizes a POSIX, Cocoa, provider or coordination error for the notice
    /// and the diagnostic log.
    static func failure(_ error: Error, coordinated: Bool = false) -> AttachmentReadError {
        if let reason = error as? AttachmentReadError { return reason }
        let ns = error as NSError
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            let inner = failure(underlying, coordinated: coordinated)
            if inner != .unreadable { return inner }
        }
        if ns.domain == NSPOSIXErrorDomain {
            return failure(posix: Int32(ns.code))
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case 257, 513: return .permissionDenied
            case 263: return .tooLarge
            case 256, 258, 259, 260, 262: return coordinated ? .downloadFailed : .unreadable
            default: return coordinated ? .downloadFailed : .unreadable
            }
        }
        if ns.domain == "NSFileProviderErrorDomain" || ns.domain == "NSFileProviderManagerErrorDomain"
            || ns.domain == "NSURLErrorDomain" || ns.domain.contains("FileProvider") || ns.domain.contains("ItemProvider") {
            return .downloadFailed
        }
        return coordinated ? .downloadFailed : .unreadable
    }

    static func failure(posix code: Int32) -> AttachmentReadError {
        switch code {
        case EACCES, EPERM: return .permissionDenied
        case EISDIR: return .directory
        case EFBIG: return .tooLarge
        default: return .unreadable
        }
    }

    private static func logFailure(_ reason: AttachmentReadError, error: Error, coordinated: Bool, securityScoped: Bool) {
        let ns = error as NSError
        let stage = coordinated ? "coordinated" : "direct"
        let scope = securityScoped ? "scoped" : "unscoped"
        log.error("attachment read failed: \(reason.rawValue, privacy: .public), \(stage, privacy: .public), \(scope, privacy: .public), \(ns.domain, privacy: .public) \(ns.code, privacy: .public)")
    }
}
