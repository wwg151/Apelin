import Foundation

/// Reading and writing one of a project's text files.
enum ProjectFileContent {
    /// The most the editor opens: a file bigger than this is one to look at
    /// in the terminal, not to scroll in a sidebar sheet.
    static let maximumByteCount = 10 * 1024 * 1024

    enum ReadError: LocalizedError {
        case tooLarge
        case notText

        var errorDescription: String? {
            switch self {
            case .tooLarge: String(localized: "This file is too large to open here.")
            case .notText: String(localized: "This file is not text.")
            }
        }
    }

    static func read(at url: URL, limit: Int = maximumByteCount) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= Int64(limit) else { throw ReadError.tooLarge }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= limit else { throw ReadError.tooLarge }
        // A NUL byte is the file system's own way of saying binary; a text
        // file may be in any encoding, so ask the text system rather than
        // assuming UTF-8.
        guard !data.contains(0), let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
        else { throw ReadError.notText }
        return text
    }

    /// Writes it back where it was, and nowhere else: the file is the one
    /// the editor was opened on, and a save never creates a path.
    static func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
