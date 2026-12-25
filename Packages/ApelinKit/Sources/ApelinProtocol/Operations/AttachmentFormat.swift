import Foundation

/// A bounded content probe shared by the composer and the receiving worker.
/// These are hints, not validation. Only a separate image decoder can produce an image MIME type.
public struct AttachmentFormat: Sendable {
    public enum Kind: Sendable {
        case text, pdf, archive, deb, executable, database, plist, media, binary
    }

    public let kind: Kind
    public let label: String
    public let mimeType: String
    public let excerpt: String?

    private init(_ kind: Kind, _ label: String, _ mimeType: String, excerpt: String? = nil) {
        self.kind = kind
        self.label = label
        self.mimeType = mimeType
        self.excerpt = excerpt
    }

    public static func inspect(_ data: Data, name: String) -> Self {
        let head = data.prefix(8192)
        let ext = (name as NSString).pathExtension.lowercased()
        func matches(_ value: String, at offset: Int = 0) -> Bool {
            head.dropFirst(offset).starts(with: value.utf8)
        }
        if matches("%PDF-") { return Self(.pdf, "PDF", "application/pdf") }
        if matches("SQLite format 3\0") { return Self(.database, "SQLite", "application/vnd.sqlite3") }
        if matches("bplist00") { return Self(.plist, "Plist", "application/x-plist") }
        if matches("!<arch>\ndebian-binary") { return Self(.deb, "DEB", "application/vnd.debian.binary-package") }
        if matches("!<arch>\n") { return Self(.binary, "ar", "application/x-archive") }
        if matches("PK\u{3}\u{4}") || matches("PK\u{5}\u{6}") || matches("PK\u{7}\u{8}") {
            // A ZIP suffix is not evidence of an app or an Office document.
            if head.range(of: Data("Payload/".utf8)) != nil, ext == "ipa" {
                return Self(.archive, "IPA · ZIP", "application/zip")
            }
            return Self(.archive, "ZIP", "application/zip")
        }
        if head.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return Self(.archive, "7z", "application/x-7z-compressed") }
        if matches("Rar!\u{1A}\u{7}") { return Self(.archive, "RAR", "application/vnd.rar") }
        if head.starts(with: [0x1F, 0x8B, 8]) { return Self(.archive, "gzip", "application/gzip") }
        if matches("BZh") { return Self(.archive, "bzip2", "application/x-bzip2") }
        if head.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0]) { return Self(.archive, "XZ", "application/x-xz") }
        if head.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) { return Self(.archive, "Zstd", "application/zstd") }
        if matches("ustar", at: 257) { return Self(.archive, "TAR", "application/x-tar") }
        if matches("070701") || matches("070702") || matches("070707") { return Self(.archive, "CPIO", "application/x-cpio") }
        if matches("\u{7F}ELF") { return Self(.executable, "ELF", "application/x-elf") }
        if head.count >= 4 {
            let magic = head.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            switch magic {
            case 0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE, 0xBEBAFECA, 0xCAFEBABF, 0xBFBAFECA:
                return Self(.executable, "Mach-O", "application/x-mach-binary")
            case 0xCAFEBABE where head.count >= 8 && head.dropFirst(4).prefix(3).allSatisfy({ $0 == 0 }) && head[head.startIndex + 7] < 32:
                return Self(.executable, "Mach-O", "application/x-mach-binary")
            default: break
            }
        }
        if matches("ftyp", at: 4) {
            if matches("qt  ", at: 8) { return Self(.media, "MOV", "video/quicktime") }
            if matches("M4A ", at: 8) { return Self(.media, "M4A", "audio/mp4") }
            if matches("mp4", at: 8) || matches("iso", at: 8) || matches("M4V ", at: 8) { return Self(.media, "MP4", "video/mp4") }
        }
        if matches("ID3") { return Self(.media, "MP3", "audio/mpeg") }
        if matches("fLaC") { return Self(.media, "FLAC", "audio/flac") }
        if matches("RIFF"), matches("WAVE", at: 8) { return Self(.media, "WAV", "audio/wav") }
        if let text = utf8(head, truncated: head.count < data.count) {
            let start = text.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            if start.hasPrefix("<plist") || (start.hasPrefix("<?xml") && start.contains("<plist")) {
                return Self(.text, "Plist · XML", "application/xml", excerpt: text)
            }
            if start.hasPrefix("<?xml") { return Self(.text, "XML", "application/xml", excerpt: text) }
            if ext == "json", start.first == "{" || start.first == "[" {
                return Self(.text, "JSON", "application/json", excerpt: text)
            }
            if ext == "csv" { return Self(.text, "CSV", "text/csv", excerpt: text) }
            if ext == "md" { return Self(.text, "Markdown", "text/markdown", excerpt: text) }
            return Self(.text, "UTF-8", "text/plain", excerpt: text)
        }
        return Self(.binary, "BIN", "application/octet-stream")
    }

    /// Cut only an incomplete final scalar; never trim invalid bytes to make a binary look like text.
    private static func utf8(_ head: Data, truncated: Bool) -> String? {
        guard !head.isEmpty, !head.contains(where: { ($0 < 32 && ![9, 10, 12, 13].contains($0)) || $0 == 127 }) else { return nil }
        if let text = String(data: head, encoding: .utf8) { return text }
        guard truncated else { return nil }
        for length in 1 ... 3 {
            let tail = head.suffix(length)
            guard let lead = tail.first, (0xC2 ... 0xF4).contains(lead),
                  tail.dropFirst().allSatisfy({ $0 & 0xC0 == 0x80 }) else { continue }
            let expected = lead < 0xE0 ? 2 : (lead < 0xF0 ? 3 : 4)
            if length < expected { return String(data: head.dropLast(length), encoding: .utf8) }
        }
        return nil
    }
}
