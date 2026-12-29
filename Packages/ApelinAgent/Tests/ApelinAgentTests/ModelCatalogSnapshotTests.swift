@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import KWWKAI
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

        let base = Model(
            id: "cn:acme-pro", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        let adopted = ModelResolver.resolving(base, catalogKey: nil, bundled: empty, snapshot: snapshotTable)
        #expect(adopted.contextWindow == 256000 && adopted.maxTokens == 64000)
        #expect(adopted.input == [.text, .image] && adopted.reasoning)
        #expect(adopted.thinkingLevelMap?["off"] == .some(nil) && adopted.thinkingLevelMap?["minimal"] == .some("low"))
        #expect(adopted.thinkingLevelMap?["low"] == .some("low") && adopted.thinkingLevelMap?["high"] == .some("high"))
        #expect(adopted.api == "openai-completions" && adopted.provider == "openai-compatible" && adopted.baseURL == "https://relay.example/v1")
        let capabilities = try #require(entry?.capabilities)
        #expect(capabilities.source == "models.dev" && capabilities.catalogProvider == "acme" && capabilities.contextWindow == 256000 && capabilities.maxTokens == 64000)
        #expect(capabilities.reasoningEfforts == [.off, .low, .high])

        // An unkeyed endpoint serving a model under the catalog's own exact
        // name keeps what it says about images, while adopting the rest.
        let exact = Model(
            id: "acme-pro", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        let exactAdopted = ModelResolver.resolving(exact, catalogKey: nil, bundled: empty, snapshot: snapshotTable)
        #expect(exactAdopted.input == [.text] && exactAdopted.contextWindow == 256000 && exactAdopted.maxTokens == 64000)

        let bundledEntry = ModelCatalogIndex.Entry(
            id: "acme-pro", provider: "acme", name: "Bundled Pro", contextWindow: 128000, maxTokens: 16000,
            acceptsImages: false, reasoning: false, efforts: [], thinkingLevelMap: nil, fromSnapshot: false,
        )
        let bundled = ModelCatalogIndex.table([(provider: "acme", models: [(id: "acme-pro", entry: bundledEntry)])])
        let preferred = ModelCatalogIndex.entry(for: "acme-pro", catalogKey: "acme", bundled: bundled, snapshot: snapshotTable)
        #expect(preferred?.fromSnapshot == false && preferred?.contextWindow == 128000)
        let preferredModel = ModelResolver.resolving(base, catalogKey: "acme", bundled: bundled, snapshot: snapshotTable)
        #expect(preferredModel.contextWindow == 128000 && preferredModel.maxTokens == 16000 && !preferredModel.reasoning && preferredModel.input == [.text])
        let preferredCapabilities = try #require(preferred?.capabilities)
        #expect(preferredCapabilities.source == "catalog" && preferredCapabilities.contextWindow == 128000 && preferredCapabilities.maxTokens == 16000)
        #expect(preferredCapabilities.reasoningEfforts?.isEmpty == true)

        let adoptedParameters = AgentModelParameters(model: adopted)
        #expect(adoptedParameters.limits?.contextWindow == 256000 && adoptedParameters.limits?.maxOutputTokens == 64000)
        #expect(adoptedParameters.limits?.reasoning == true && adoptedParameters.reasoningEfforts?.contains(.high) == true)
        #expect(adoptedParameters.wireAPI == "openai-completions")
        let fromEntry = AgentModelParameters(entry: try #require(entry))
        #expect(fromEntry.limits?.contextWindow == 256000 && fromEntry.reasoningEfforts == capabilities.reasoningEfforts)
    }
}
