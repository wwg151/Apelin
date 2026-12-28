import ApelinProtocol
import CryptoKit
import Foundation
import KWWKAI

struct WorkflowFile: Codable, Sendable {
    let attachment: AgentAttachment
    let digest: Data

    static func save(_ file: PromptFile, in root: ScopedRoot) throws -> Self {
        let limit = file.video?.time == nil ? AgentPromptRequest.maximumUploadBytes : AgentVideoPart.maximumFrameBytes
        guard file.data.count <= limit else {
            throw ApelinError(.badRequest, "Attachment too large / 附件过大")
        }
        let path = "Attachments/" + UUID().uuidString.lowercased()
        try root.resolveForWrite(path).commit(file.data, exclusive: true)
        let saved = AgentAttachment(path: path, name: String(file.name.prefix(255)), mimeType: file.mimeType, video: file.video)
        return Self(attachment: saved, digest: Data(SHA256.hash(data: file.data)))
    }

    func read(in root: ScopedRoot) throws -> PromptFile {
        let path = attachment.path
        let limit = attachment.video?.time == nil ? AgentPromptRequest.maximumUploadBytes : AgentVideoPart.maximumFrameBytes
        guard let id = UUID(uuidString: (path as NSString).lastPathComponent), path == "Attachments/" + id.uuidString.lowercased(),
              let real = try? root.resolveExisting(path), root.relative(real) == path,
              let data = try? ProjectFileTools(root: root).readData(real, limit: limit),
              Data(SHA256.hash(data: data)) == digest else {
            throw ApelinError(.badRequest, "Attachment missing or changed / 附件缺失或已变化: \(PromptFile.label(attachment.name))")
        }
        return PromptFile(name: attachment.name, mimeType: attachment.mimeType, data: data, video: attachment.video)
    }

    static func input(_ text: String, messages: [WorkflowState.Supplement], root: ScopedRoot, model: Model) throws -> (text: String, images: [ImageContent]) {
        var result = text
        var images: [ImageContent] = []
        let limit = model.input.contains(.image) ? PromptImages.limit(for: model) : 0
        for message in messages where !message.attachments.isEmpty {
            let files = try (message.files ?? []).map { try $0.read(in: root) }
            let remaining = max(0, limit - images.count)
            let shown = PromptImages(files, limit: remaining)
            images += shown.images.prefix(remaining)
            result += "\n\n" + PromptFile.appendingManifest(to: "Attachment group \(message.id.uuidString)", files: files, saved: message.attachments, videoNote: shown.note)
        }
        return (result, images)
    }
}
