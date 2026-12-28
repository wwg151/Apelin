import ApelinProtocol
import os
import PhotosUI
import ScrubberKit
import UIKit
import UniformTypeIdentifiers

enum ComposerImportAction {
    case camera, photos, files, web, paste
    case text(String), image(UIImage), drop([NSItemProvider]), externalFiles([AttachmentImportRequest])
}

final class ComposerAttachmentImport: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
    PHPickerViewControllerDelegate, UIDocumentPickerDelegate
{
    @objc dynamic weak var presenter: UIViewController?
    let receive: (ComposerAttachment) -> Void
    private let existingSizes: [Int]

    init(presenter: UIViewController, existingSizes: [Int], receive: @escaping (ComposerAttachment) -> Void) {
        self.presenter = presenter
        self.existingSizes = existingSizes
        self.receive = receive
    }

    func perform(_ action: ComposerImportAction) {
        switch action {
        case .camera: camera()
        case .photos: photos()
        case .files: files()
        case .web: web()
        case .paste: paste()
        case let .text(content): importText(content)
        case let .image(image): importImage(image)
        case let .drop(providers): drop(providers)
        case let .externalFiles(requests): importFiles(requests)
        }
    }

    @objc dynamic func camera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            presenter?.presentNotice(title: "Camera Unavailable", message: String(localized: "This device does not have an available camera."))
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    @objc dynamic func photos() {
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = 4
        configuration.filter = .any(of: [.images, .videos])
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    @objc dynamic func files() {
        // Accept unknown types too; the attachment reader rejects folders and oversized files, not extensions.
        // Open in place so Files need not create an Inbox copy before notifying us.
        // Keep the original URLs for the reader's scoped, coordinated access.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        presenter?.present(picker, animated: true) {
            AttachmentFileReader.log.notice("Files picker presented")
        }
    }

    @objc dynamic func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        if let image = info[.originalImage] as? UIImage {
            importImage(image)
        }
    }

    @objc dynamic func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let providers = results.map(\.itemProvider)
        importVideos(providers.filter(Self.isVideo).map(VideoSource.provider))
        for provider in providers where !Self.isVideo(provider) {
            provider.loadObject(ofClass: UIImage.self) { [self] reading, _ in
                guard let image = reading as? UIImage else { return }
                Task { @MainActor in importImage(image) }
            }
        }
    }

    @objc dynamic func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // Acquire each grant now, before dismissal, progress UI and any earlier files in the batch.
        AttachmentFileReader.log.notice("Files selection received: \(urls.count, privacy: .public)")
        importFiles(urls.map { AttachmentImportRequest(url: $0, securityScoped: true) })
    }

    private func importFiles(_ files: [AttachmentImportRequest]) {
        var sources: [VideoSource] = [], requests: [AttachmentImportRequest] = []
        for request in files {
            if Self.isVideo(request.url) {
                sources.append(.file(request))
            } else {
                requests.append(request)
            }
        }
        Task { @MainActor [self, requests, sources] in
            await pickerDidClose()
            guard let presenter else { return }
            guard !requests.isEmpty || !sources.isEmpty else {
                presenter.presentNotice(title: "Unable to Import File", message: AttachmentReadError.unreadable.message)
                return
            }
            guard !requests.isEmpty else {
                importVideos(sources)
                return
            }
            do {
                let outcome = try await ProgressCard.run(
                    title: String(localized: "Reading File"), message: "", cancellable: false, from: presenter,
                ) { [existingSizes] _ in
                    await AttachmentFileReader.readBatch(requests, limit: ComposerBehavior.maxAttachmentBytes, existingSizes: existingSizes)
                }
                for attachment in outcome.attachments { receive(attachment) }
                if outcome.failures.isEmpty {
                    importVideos(sources)
                } else {
                    presenter.presentNotice(title: "Unable to Import File", message: AttachmentFileReader.summary(of: outcome.failures)) { [self] in
                        importVideos(sources)
                    }
                }
            } catch {
                presenter.presentNotice(title: "Unable to Import File", message: AttachmentReadError.unreadable.message) { [self] in
                    importVideos(sources)
                }
            }
        }
    }

    @objc dynamic func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        AttachmentFileReader.log.notice("Files picker cancelled")
    }

    @objc dynamic func drop(_ providers: [NSItemProvider]) {
        for provider in providers where !Self.isVideo(provider) {
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { [self] url, error in
                let result = Result { () throws -> ComposerAttachment in
                    guard let url else {
                        if let error {
                            throw AttachmentFileReader.failure(error, coordinated: true)
                        }
                        throw AttachmentReadError.unreadable
                    }
                    return try AttachmentFileReader.readSynchronously(
                        AttachmentImportRequest(url: url), limit: ComposerBehavior.maxAttachmentBytes,
                    )
                }
                Task { @MainActor in deliver(result) }
            }
        }
        importVideos(providers.filter(Self.isVideo).map(VideoSource.provider))
    }

    private func deliver(_ result: Result<ComposerAttachment, any Error>) {
        do {
            // A file representation already has a name and bytes; don't flatten a dropped GIF or PNG to JPEG.
            receive(try result.get())
        } catch {
            let message = (error as? AttachmentReadError)?.message ?? error.readableMessage
            presenter?.presentNotice(title: "Unable to Import File", message: message)
        }
    }

    @objc dynamic func importImage(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.85), data.count <= ComposerBehavior.maxAttachmentBytes else {
            presenter?.presentNotice(title: "Unable to Import Image", message: String(localized: "Choose an image no larger than \(ComposerBehavior.attachmentLimitMB) MB."))
            return
        }
        receive(ComposerAttachment(name: String(localized: "Image") + ".jpeg", data: data, text: nil, isImage: true))
    }

    @objc dynamic func importText(_ text: String, name: String = String(localized: "Pasted Text")) {
        guard !text.isEmpty else { return }
        receive(.document(name: name + ".txt", data: Data(text.utf8)))
    }

    @objc dynamic func paste() {
        if let image = UIPasteboard.general.image {
            importImage(image)
        } else if case let videos = UIPasteboard.general.itemProviders.filter(Self.isVideo), !videos.isEmpty {
            drop(videos)
        } else if let text = UIPasteboard.general.string {
            importText(text)
        }
    }

    @objc dynamic func web(typed: String = "") {
        let alert = UIAlertController(title: String(localized: "Capture Web Content"), message: String(localized: "Enter the webpage address to attach its text."), preferredStyle: .alert)
        alert.addTextField {
            $0.text = typed
            $0.placeholder = "example.com"
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.accessibilityLabel = String(localized: "Web Address")
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Capture"), style: .default) { [self, weak alert] _ in
            let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let url = WebAddress.url(from: value) else {
                presenter?.presentNotice(title: "Invalid Web Address", message: String(localized: "Enter a web address, such as example.com.")) { [weak self] in
                    guard !value.isEmpty else { return }
                    self?.web(typed: value)
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self, let presenter else { return }
                do {
                    let document: Scrubber.Document? = try await ProgressCard.run(title: String(localized: "Fetching Content"), message: url.absoluteString, cancellable: false, from: presenter) { _ in
                        await withCheckedContinuation { continuation in Scrubber.document(for: url) { continuation.resume(returning: $0) } }
                    }
                    guard let document, !document.textDocument.isEmpty else {
                        throw ApelinError(.unavailable, String(localized: "The webpage did not return readable content."))
                    }
                    importText(document.textDocument, name: document.title)
                } catch {
                    presenter.presentNotice(title: "Unable to Capture Webpage", message: error.readableMessage)
                }
            }
        })
        presenter?.present(alert, animated: true)
    }
}
