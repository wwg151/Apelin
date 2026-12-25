import ImageIO
import QuickLook
import UIKit
import UniformTypeIdentifiers

final class ComposerAttachmentPreview: QLPreviewController, QLPreviewControllerDataSource {
    private let directory: URL
    private let files: [URL]

    convenience init(attachment: ComposerAttachment) throws {
        try self.init(attachments: [attachment], selectedID: attachment.id)
    }

    init(attachments: [ComposerAttachment], selectedID: UUID) throws {
        let selected = attachments.firstIndex { $0.id == selectedID } ?? 0
        let pages = attachments.map(\.previewPages)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.directory = directory
        do {
            files = try pages.joined().enumerated().map { index, attachment in
                let folder = directory.appendingPathComponent(String(index), isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var name = attachment.safeFilename
                if attachment.isImage, (name as NSString).pathExtension.isEmpty,
                   let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
                   let type = CGImageSourceGetType(source),
                   let suffix = UTType(type as String)?.preferredFilenameExtension
                {
                    name += "." + suffix
                }
                let file = folder.appendingPathComponent(name)
                try attachment.data.write(to: file, options: .atomic)
                return file
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        super.init(nibName: nil, bundle: nil)
        dataSource = self
        currentPreviewItemIndex = pages.prefix(selected).reduce(0) { $0 + $1.count }
    }

    /// Keep the original (and its sharing URL) alive even if Quick Look cannot render it.
    static func viewer(for attachments: [ComposerAttachment], selectedID: UUID) throws -> UIViewController {
        let preview = try ComposerAttachmentPreview(attachments: attachments, selectedID: selectedID)
        guard attachments.count == 1, let item = attachments.first, item.video == nil, !item.isImage,
              let file = preview.files.first else { return preview }
        let format = item.format
        let canRender = QLPreviewController.canPreview(file as NSURL)
        let useSystem: Bool
        switch format.kind {
        case .executable, .database, .deb, .plist: useSystem = false
        case .text: useSystem = UTType(filenameExtension: file.pathExtension)?.conforms(to: .text) == true
        case .archive: useSystem = ["docx", "xlsx", "pptx", "pages", "key", "numbers"].contains(file.pathExtension.lowercased())
        case .binary: useSystem = !item.data.isEmpty && ["doc", "xls", "ppt", "rtf", "usdz", "mov", "avi", "mkv", "m4v", "mp4"].contains(file.pathExtension.lowercased())
        case .pdf, .media: useSystem = true
        }
        if canRender && useSystem { return preview }

        let controller = UIViewController()
        controller.title = file.lastPathComponent
        let body = UITextView()
        body.backgroundColor = .systemBackground
        body.isEditable = false
        body.adjustsFontForContentSizeCategory = true
        body.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        body.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        var lines = [item.fileDetails, format.mimeType, ""]
        if let text = format.excerpt {
            lines.append(text)
            if text.utf8.count < item.data.count { lines.append("…") }
        } else {
            let bytes = item.data.prefix(512)
            for offset in stride(from: 0, to: bytes.count, by: 8) {
                let row = bytes.dropFirst(offset).prefix(8).map { String(format: "%02X", Int($0)) }
                lines.append(String(format: "%04X  ", offset) + row.joined(separator: " "))
            }
            if bytes.count < item.data.count { lines.append("…") }
        }
        body.text = lines.joined(separator: "\n")
        controller.view = body
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak controller] _ in
            controller?.dismiss(animated: true)
        })
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak controller, preview] _ in
            guard let controller else { return }
            let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = controller.navigationItem.rightBarButtonItem
            activity.completionWithItemsHandler = { _, _, _, _ in withExtendedLifetime(preview) {} }
            controller.present(activity, animated: true)
        })
        controller.navigationItem.rightBarButtonItem?.accessibilityLabel = String(localized: "Share")
        controller.navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "Done")
        return UINavigationController(rootViewController: controller)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(attachment:)")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    @objc dynamic func numberOfPreviewItems(in _: QLPreviewController) -> Int {
        files.count
    }

    @objc dynamic func previewController(_: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        files[index] as NSURL
    }
}

private extension ComposerAttachment {
    /// A video that was too large to attach has only its frames to show.
    var previewPages: [ComposerAttachment] {
        guard let video, data.isEmpty else { return [self] }
        return video.frames.map { ComposerAttachment(name: VideoFramePlan.frameName(video: name, time: $0.time), data: $0.data, isImage: true) }
    }
}
