import struct ApelinProtocol.AttachmentFormat
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct ComposerDraft: Codable, Sendable {
    var id = UUID()
    var text = ""
    var attachments: [ComposerAttachment] = []
    /// A decision has its own form to return to, even after an interrupted send.
    var reviewRevision: UUID?

    var submission: Self? {
        var result = self
        result.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.text.isEmpty {
            guard !attachments.isEmpty else { return nil }
            result.text = String(localized: "Added \(attachments.count) attachments")
        }
        return result
    }

    var confirmation: String {
        ([text] + attachments.map(\.safeFilename)).joined(separator: "\n")
    }
}

struct ComposerAttachment: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var name: String
    var data: Data
    var text: String?
    var isImage = false
    var video: ComposerVideo?

    /// The preview is optional. Even a file with no readable text keeps all its bytes.
    static func document(name: String, data: Data) -> Self {
        let format = AttachmentFormat.inspect(data, name: name)
        var text = format.excerpt
        if format.kind == .pdf, let document = PDFDocument(data: data),
           !document.isLocked, document.allowsCopying, document.pageCount > 0,
           let firstPage = document.page(at: 0)?.string {
            text = String(firstPage.prefix(8192))
        }
        return Self(name: name, data: data, text: text)
    }

    var format: AttachmentFormat { AttachmentFormat.inspect(data, name: name) }

    var fileDetails: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        return String(localized: "\(format.label), \(size)")
    }

    /// Never allow display metadata to supply a path, a hidden file or a parent directory.
    var safeFilename: String {
        let forbidden = CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn: "/\\:"))
        let clean = name.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if !clean.isEmpty, clean.utf8.count <= 200 { return clean }
        let suffix = (clean as NSString).pathExtension
        return id.uuidString + (suffix.isEmpty || suffix.utf8.count > 20 ? "" : "." + suffix)
    }

    /// Returns a MIME type only after ImageIO can decode a real image frame.
    /// A filename, MIME declaration, or magic prefix alone is not sufficient.
    static func verifiedImageMIMEType(_ data: Data) -> String? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String),
              type.conforms(to: .image),
              let mime = type.preferredMIMEType,
              mime.hasPrefix("image/"),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard index < CGImageSourceGetCount(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= (64 * 1024 * 1024) / height
        else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 32,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) != nil,
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { return nil }
        return mime
    }

    var wireMIMEType: String {
        if isImage {
            return Self.verifiedImageMIMEType(data) ?? "application/octet-stream"
        }
        if video != nil, let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType,
           mime.hasPrefix("video/") { return mime }
        return format.mimeType
    }
}
