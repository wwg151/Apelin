@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import Testing

@Suite("models.dev snapshot catalog")
struct ModelCatalogSnapshotTests {
    @Test
    func `snapshot row fills a model kwwk does not know and a bundled row wins`() throws {
        let generated = ISO8601DateFormatter().string(from: Date())
        let json = """
        {"generatedAt":"\(generated)","source":"https://models.dev/api.json","models":{"acme":{"acme-pro":{"name":"Acme Pro","context":256000,"output":64000,"input":["text","image"],"reasoning":true,"efforts":["low","high"]}}}}
        """
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("apelin-model-catalog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try ModelSnapshot.install(Data(json.utf8), in: root)
        let snapshot = try #require(ModelSnapshot.load(in: root))
        let snapshotTable = ModelCatalogIndex.snapshotTable(snapshot)
        let empty = ModelCatalogIndex.table([])

        let entry = ModelCatalogIndex.entry(for: "cn:acme-pro", catalogKey: "acme", bundled: empty, snapshot: snapshotTable)
        #expect(entry?.id == "acme-pro" && entry?.fromSnapshot == true)
        #expect(entry?.contextWindow == 256000 && entry?.maxTokens == 64000)
        #expect(entry?.acceptsImages == true && entry?.reasoning == true && entry?.efforts == ["low", "high"])

        let bundledEntry = ModelCatalogIndex.Entry(
            id: "acme-pro", provider: "acme", name: "Bundled Pro", contextWindow: 128000, maxTokens: 16000,
            acceptsImages: false, reasoning: false, efforts: [], thinkingLevelMap: nil, fromSnapshot: false,
        )
        let bundled = ModelCatalogIndex.table([(provider: "acme", models: [(id: "acme-pro", entry: bundledEntry)])])
        let preferred = ModelCatalogIndex.entry(for: "acme-pro", catalogKey: "acme", bundled: bundled, snapshot: snapshotTable)
        #expect(preferred?.fromSnapshot == false && preferred?.contextWindow == 128000)
    }
}
