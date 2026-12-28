import ApelinCore
import ApelinProtocol
import Darwin
import Foundation
import os

/// Why a file handed over by a picker, drop or provider was not attached.
enum AttachmentReadError: String, Error, Equatable, Sendable, LocalizedError {
    case directory
    case tooLarge
    case messageTooLarge
    case permissionDenied
    case downloadFailed
    case unreadable

    var errorDescription: String? {
        switch self {
        case .directory: return String(localized: "Folders cannot be attached. Choose a file instead.")
        case .tooLarge: return String(localized: "Choose a file no larger than \(ComposerBehavior.attachmentLimitMB) MB.")
        case .messageTooLarge: return ComposerBehavior.attachmentLimitMessage()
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

/// Split the scene's unordered URLs before routing anything. Keep the original
/// provider URLs and acquire their grants while the scene callback is still running.
struct ExternalOpenBatch {
    private(set) var links: [URL] = []
    private(set) var transfers: [URL] = []
    private(set) var attachments: [AttachmentImportRequest] = []

    init(_ urls: [URL]) {
        var seenTransfers = Set<String>()
        for url in urls.sorted(by: { $0.absoluteString < $1.absoluteString }) {
            if !url.isFileURL {
                links.append(url)
            } else if TransferKind(fileName: url.lastPathComponent) != nil {
                if seenTransfers.insert(url.absoluteString).inserted { transfers.append(url) }
            } else {
                attachments.append(AttachmentImportRequest(url: url, securityScoped: true))
            }
        }
    }
}

/// Acquire the file grant in the scene or picker callback. The batch and any queued
/// video share this lifetime, including cancellation or an abandoned draft.
final class AttachmentImportRequest: Sendable {
    let url: URL
    let name: String
    let securityScoped: Bool
    let coordinated: Bool
    private let accessing: Bool

    init(url: URL, name: String? = nil, securityScoped: Bool = false, coordinated: Bool = true) {
        self.url = url
        self.securityScoped = securityScoped
        self.coordinated = coordinated
        accessing = securityScoped && url.startAccessingSecurityScopedResource()
        self.name = name ?? url.lastPathComponent
        if securityScoped, !accessing {
            // A local file may already be readable without a new grant.
            AttachmentFileReader.log.notice("Files URL supplied no additional scope")
        }
    }

    deinit {
        if accessing { url.stopAccessingSecurityScopedResource() }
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
    static let log = Logger(subsystem: "wiki.qaq.apelin", category: "AttachmentImport")

    static func read(_ request: AttachmentImportRequest, limit: Int) async throws -> ComposerAttachment {
        try await Task.detached(priority: .userInitiated) {
            try readSynchronously(request, limit: limit)
        }.value
    }

    /// Reads a batch of picked files: each success is kept, and each failure is named for the summary.
    static func readBatch(_ requests: [AttachmentImportRequest], limit: Int, existingSizes: [Int] = []) async -> AttachmentImportOutcome {
        var outcome = AttachmentImportOutcome()
        var remaining = AgentPromptRequest.maximumMessageFileBytes
        for size in existingSizes { remaining = max(0, remaining - size) }
        for request in requests {
            guard existingSizes.count + outcome.attachments.count < AgentPromptRequest.maximumAttachments else {
                outcome.failures.append(.init(name: request.name, reason: .messageTooLarge))
                continue
            }
            do {
                let attachment = try await read(request, limit: min(limit, remaining))
                remaining -= attachment.data.count
                outcome.attachments.append(attachment)
            } catch {
                let reason = failure(error)
                let exceedsMessageLimit = remaining < limit && reason == .tooLarge
                outcome.failures.append(.init(name: request.name, reason: exceedsMessageLimit ? .messageTooLarge : reason))
            }
        }
        return outcome
    }

    /// Blocking form for callbacks whose temporary URL lives only until they return.
    static func readSynchronously(_ request: AttachmentImportRequest, limit: Int) throws -> ComposerAttachment {
        try withFile(request) { local in
            try readDelivered(at: local, name: request.name, limit: limit)
        }
    }

    /// Both the byte reader and video staging must finish before relinquishing provider access.
    private static func withFile<T>(_ request: AttachmentImportRequest, _ body: (URL) throws -> T) throws -> T {
        defer { withExtendedLifetime(request) {} }
        let url = request.url
        guard url.isFileURL, !url.path.isEmpty, !CanonicalPath.containsNUL(url.path) else {
            throw AttachmentReadError.unreadable
        }
        do {
            guard request.coordinated else { return try body(url) }
            if request.securityScoped,
               let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey]) {
                if values.isDirectory == true { throw AttachmentReadError.directory }
                if values.ubiquitousItemDownloadingStatus == .notDownloaded {
                    // This only schedules a download. Coordination below waits for readable contents,
                    // even when a provider doesn't support the explicit iCloud download request.
                    do {
                        try FileManager.default.startDownloadingUbiquitousItem(at: url)
                    } catch {
                        log.notice("iCloud download request failed: \((error as NSError).code, privacy: .public); coordinating read")
                    }
                }
            }
            return try coordinatedRead(at: url, body)
        } catch {
            let reason = failure(error, coordinated: request.coordinated)
            logFailure(reason, error: error, coordinated: request.coordinated, securityScoped: request.securityScoped)
            throw reason
        }
    }

    /// Reads a file the system already delivered to a local URL in a coordinated read
    /// or a staged copy: regular file, bounded bytes, original name and exact data.
    static func readDelivered(at url: URL, name: String, limit: Int) throws -> ComposerAttachment {
        let data = try readBytes(at: url, limit: limit)
        if ComposerAttachment.verifiedImageMIMEType(data) != nil {
            return ComposerAttachment(name: name, data: data, isImage: true)
        }
        return .document(name: name, data: data)
    }

    /// Replayed files and imports both need a bounded read even if the file grows after stat.
    static func readBytes(at url: URL, limit: Int) throws -> Data {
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
        return data
    }

    /// Copies a picked or dropped video into a folder of its own, keeping its
    /// original filename and reading it through the same scope and coordination.
    static func copySynchronously(_ request: AttachmentImportRequest, into folder: URL) throws -> URL {
        try withFile(request) { source in
            let name = request.url.lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !CanonicalPath.containsNUL(name) else {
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
