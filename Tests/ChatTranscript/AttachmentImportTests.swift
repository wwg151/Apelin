import ApelinProtocol
import Darwin
import Foundation

func checkAttachmentImport() async throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("apelin-attachment-import-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let limit = 32 * 1024 * 1024

    func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func read(_ url: URL, name: String? = nil) async throws -> ComposerAttachment {
        try await AttachmentFileReader.read(AttachmentImportRequest(url: url, name: name), limit: limit)
    }

    // Unknown and missing extensions keep their original name and exact bytes.
    let unknownBytes = Data([0x00, 0xFF, 0x13, 0x37, 0x80, 0x01])
    let unknownURL = try write("archive.unknown+x", unknownBytes)
    let unknown = try await read(unknownURL)
    check(unknown.name == "archive.unknown+x" && unknown.data == unknownBytes && !unknown.isImage && unknown.video == nil)
    check(unknown.wireMIMEType == "application/octet-stream")

    let cache = ChatAttachmentCache(), chat = UUID()
    cache.store(unknown, at: unknownURL.path, in: chat)
    let denied = cache.read(at: unknownURL.path, in: chat, limit: unknownBytes.count - 1) { unknown }
    check(denied == nil)
    let accepted = cache.read(at: unknownURL.path, in: chat, limit: unknownBytes.count) { unknown }
    check(accepted?.id == unknown.id)
    cache.remove(chat)
    let removed = cache.read(at: unknownURL.path, in: chat, limit: limit) { nil }
    check(removed == nil)

    let plainBytes = Data("plain text\n".utf8)
    let plainURL = try write("README", plainBytes)
    let noExtension = try await read(plainURL)
    check(noExtension.name == "README" && noExtension.data == plainBytes && !noExtension.isImage && noExtension.video == nil)
    check(noExtension.text == "plain text\n")

    // A scene can deliver links, Apelin transfers and ordinary documents together.
    let link = URL(string: "apelin://project/example")!
    let transfers = ["a.apetc", "b.APESDK", "c.apeproj"].map { root.appendingPathComponent($0) }
    let packages = try ["a.deb", "b.ipa", "c.zip"].map { try write($0, unknownBytes) }
    let batch = ExternalOpenBatch([link, plainURL] + transfers + Array(packages.reversed()))
    check(batch.links == [link] && batch.transfers == transfers)
    let withDuplicateTransfer = ExternalOpenBatch([transfers[0], transfers[0]])
    check(withDuplicateTransfer.transfers == [transfers[0]])
    check(batch.attachments.map(\.url) == [plainURL] + packages)
    check(batch.attachments.allSatisfy { $0.securityScoped && $0.coordinated })
    await Task.yield()
    let shared = await AttachmentFileReader.readBatch(batch.attachments, limit: limit)
    check(shared.failures.isEmpty && shared.attachments.map(\.data) == [plainBytes, unknownBytes, unknownBytes, unknownBytes])
    let sharedDraft = try roundTrip(ComposerDraft(text: "existing", attachments: shared.attachments))
    check(sharedDraft.text == "existing" && sharedDraft.attachments.map(\.name) == ["README", "a.deb", "b.ipa", "c.zip"])

    // An empty file is still a regular file of zero bytes.
    let emptyURL = try write("empty.bin", Data())
    let empty = try await read(emptyURL)
    check(empty.name == "empty.bin" && empty.data.isEmpty && empty.text == nil && empty.video == nil)

    // TypeScript `ts` and a binary wearing a video suffix are ordinary files here.
    let scriptBytes = Data("const answer: number = 42\n".utf8)
    let scriptURL = try write("script.ts", scriptBytes)
    let script = try await read(scriptURL)
    check(script.name == "script.ts" && script.data == scriptBytes && script.video == nil && !script.isImage)
    let fakeVideoBytes = Data([0x00, 0x01, 0x02, 0xFF, 0x00])
    let fakeVideoURL = try write("fake.mp4", fakeVideoBytes)
    let fakeVideo = try await read(fakeVideoURL)
    check(fakeVideo.name == "fake.mp4" && fakeVideo.data == fakeVideoBytes && fakeVideo.video == nil && !fakeVideo.isImage)

    // A real image keeps its bytes and is marked as an image only after ImageIO verifies it.
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgaPgPAAIDAYAkYfWXAAAAAElFTkSuQmCC")!
    let pngURL = try write("pixel.png", png)
    let image = try await read(pngURL)
    check(image.name == "pixel.png" && image.data == png && image.isImage && image.wireMIMEType == "image/png")

    let picked = await AttachmentFileReader.readBatch([
        AttachmentImportRequest(url: pngURL, coordinated: false),
        AttachmentImportRequest(url: unknownURL, coordinated: false),
    ], limit: limit)
    check(picked.failures.isEmpty && picked.attachments.map(\.data) == [png, unknownBytes])
    check(picked.attachments.first?.isImage == true)
    let localCopy = try AttachmentFileReader.copySynchronously(AttachmentImportRequest(url: fakeVideoURL, coordinated: false), into: root)
    let copiedBytes = try Data(contentsOf: localCopy)
    check(copiedBytes == fakeVideoBytes && localCopy.lastPathComponent == fakeVideoURL.lastPathComponent)

    // Files opens in place. A local URL can be readable even if it grants no additional scope.
    let inPlace = await AttachmentFileReader.readBatch([
        AttachmentImportRequest(url: plainURL, securityScoped: true),
        AttachmentImportRequest(url: unknownURL, securityScoped: true),
        AttachmentImportRequest(url: pngURL, securityScoped: true),
    ], limit: limit)
    check(inPlace.failures.isEmpty)
    check(inPlace.attachments.map(\.name) == ["README", "archive.unknown+x", "pixel.png"])
    check(inPlace.attachments.map(\.data) == [plainBytes, unknownBytes, png])
    let videoRequest = AttachmentImportRequest(url: fakeVideoURL, securityScoped: true)
    await Task.yield()
    let scopedCopy = try AttachmentFileReader.copySynchronously(videoRequest, into: root)
    let scopedBytes = try Data(contentsOf: scopedCopy)
    check(scopedBytes == fakeVideoBytes && scopedCopy.lastPathComponent == fakeVideoURL.lastPathComponent)

    // Draft restoration keeps the attachment's filename and bytes as they were imported.
    let draft = ComposerDraft(text: "", attachments: [unknown, script])
    let restored = try roundTrip(draft)
    check(restored.attachments == draft.attachments)

    // A folder is rejected as a folder, not as an unreadable file.
    let folderURL = root.appendingPathComponent("Folder", isDirectory: true)
    try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
    do {
        _ = try await read(folderURL)
        check(false, "folder imported as a file")
    } catch {
        check((error as? AttachmentReadError) == .directory)
    }

    // Exactly 32 MiB is accepted; one byte more is refused as too large.
    let exactURL = try write("exact.bin", Data(count: limit))
    let exact = try await read(exactURL)
    check(exact.name == "exact.bin" && exact.data.count == limit && exact.data.first == 0 && exact.data.last == 0)
    let overURL = try write("over.bin", Data(count: limit + 1))
    do {
        _ = try await read(overURL)
        check(false, "oversized file imported")
    } catch {
        check((error as? AttachmentReadError) == .tooLarge)
    }

    // A multi-file pick keeps each success and reports each failed file by name.
    let goodURL = try write("good.dat", Data([1, 2, 3]))
    let largeSmallLimitURL = try write("large.dat", Data(count: 9))
    let outcome = await AttachmentFileReader.readBatch([
        AttachmentImportRequest(url: goodURL, name: "good.dat"),
        AttachmentImportRequest(url: folderURL, name: "Folder"),
        AttachmentImportRequest(url: largeSmallLimitURL, name: "large.dat"),
    ], limit: 8)
    check(outcome.attachments.map(\.name) == ["good.dat"] && outcome.attachments.first?.data == Data([1, 2, 3]))
    check(outcome.failures.map(\.name) == ["Folder", "large.dat"])
    check(outcome.failures.map(\.reason) == [.directory, .tooLarge])
    let summary = AttachmentFileReader.summary(of: outcome.failures)
    check(summary.contains("Folder") && summary.contains("large.dat") && summary.split(separator: "\n").count == 2)

    // A nearly full draft skips a file that won't fit, then uses the last bytes and slot.
    let cap = AgentPromptRequest.maximumMessageFileBytes
    let partial = await AttachmentFileReader.readBatch([
        AttachmentImportRequest(url: goodURL),
        AttachmentImportRequest(url: largeSmallLimitURL),
        AttachmentImportRequest(url: unknownURL),
        AttachmentImportRequest(url: goodURL),
    ], limit: cap, existingSizes: [cap - 9])
    check(partial.attachments.map(\.name) == ["good.dat", "archive.unknown+x"])
    check(partial.failures.map(\.name) == ["large.dat", "good.dat"])
    check(partial.failures.map(\.reason) == [.messageTooLarge, .messageTooLarge])
    let crowded = await AttachmentFileReader.readBatch([
        AttachmentImportRequest(url: goodURL), AttachmentImportRequest(url: emptyURL),
    ], limit: cap, existingSizes: Array(repeating: 1, count: 7))
    check(crowded.attachments.map(\.name) == ["good.dat"])
    check(crowded.failures.map(\.reason) == [.messageTooLarge])

    // Drop's file representation is gone once its callback returns: the synchronous read and stage copy finish inside it.
    let droppedData = Data([0xAA, 0xBB, 0xCC])
    let droppedURL = try write("dropped.bin", droppedData)
    let dropped = try AttachmentFileReader.readSynchronously(AttachmentImportRequest(url: droppedURL), limit: limit)
    check(dropped.name == "dropped.bin" && dropped.data == droppedData && dropped.video == nil)
    let stagedFolder = root.appendingPathComponent("staged", isDirectory: true)
    try fm.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
    let staged = try AttachmentFileReader.copySynchronously(AttachmentImportRequest(url: droppedURL), into: stagedFolder)
    check(staged.lastPathComponent == "dropped.bin")
    let stagedData = try Data(contentsOf: staged)
    check(stagedData == droppedData)
    do {
        _ = try AttachmentFileReader.copySynchronously(AttachmentImportRequest(url: folderURL, securityScoped: true), into: stagedFolder)
        check(false, "folder copied as a video")
    } catch {
        check((error as? AttachmentReadError) == .directory)
    }

    // Classification keeps permission, oversize, provider download and raw I/O failures apart.
    check(AttachmentFileReader.failure(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))) == .permissionDenied)
    check(AttachmentFileReader.failure(NSError(domain: NSPOSIXErrorDomain, code: Int(EISDIR))) == .directory)
    check(AttachmentFileReader.failure(NSError(domain: NSCocoaErrorDomain, code: 257)) == .permissionDenied)
    check(AttachmentFileReader.failure(NSError(domain: NSCocoaErrorDomain, code: 263)) == .tooLarge)
    check(AttachmentFileReader.failure(NSError(domain: "NSFileProviderErrorDomain", code: -1001)) == .downloadFailed)
    check(AttachmentFileReader.failure(NSError(domain: NSCocoaErrorDomain, code: 260), coordinated: true) == .downloadFailed)
    check(AttachmentFileReader.failure(NSError(domain: NSCocoaErrorDomain, code: 260)) == .unreadable)
    print("ok: attachment files keep any format and bytes, with limits, directory rejection and per-file failures")
}
