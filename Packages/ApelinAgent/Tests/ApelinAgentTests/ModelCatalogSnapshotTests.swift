@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import KWWKAI
import Testing

@Suite("models.dev snapshot catalog")
struct ModelCatalogSnapshotTests {
    @Test
    func `snapshot row fills a model kwwk does not know and refreshes a bundled row`() throws {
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
        // Keyed and unkeyed lookups refresh the limits from the same
        // provider's snapshot row while keeping the bundled capabilities.
        let preferred = ModelCatalogIndex.entry(for: "acme-pro", catalogKey: "acme", bundled: bundled, snapshot: snapshotTable)
        #expect(preferred?.fromSnapshot == true && preferred?.contextWindow == 256000 && preferred?.maxTokens == 64000)
        #expect(preferred?.provider == "acme" && preferred?.acceptsImages == false && preferred?.reasoning == false)
        let preferredModel = ModelResolver.resolving(base, catalogKey: "acme", bundled: bundled, snapshot: snapshotTable)
        #expect(preferredModel.contextWindow == 256000 && preferredModel.maxTokens == 64000 && !preferredModel.reasoning && preferredModel.input == [.text])
        let preferredCapabilities = try #require(preferred?.capabilities)
        #expect(preferredCapabilities.source == "models.dev" && preferredCapabilities.contextWindow == 256000 && preferredCapabilities.maxTokens == 64000)
        #expect(preferredCapabilities.reasoningEfforts?.isEmpty == true)

        let adoptedParameters = AgentModelParameters(model: adopted)
        #expect(adoptedParameters.limits?.contextWindow == 256000 && adoptedParameters.limits?.maxOutputTokens == 64000)
        #expect(adoptedParameters.limits?.reasoning == true && adoptedParameters.reasoningEfforts?.contains(.high) == true)
        #expect(adoptedParameters.wireAPI == "openai-completions")
        let fromEntry = AgentModelParameters(entry: try #require(entry))
        #expect(fromEntry.limits?.contextWindow == 256000 && fromEntry.reasoningEfforts == capabilities.reasoningEfforts)
    }

    @Test
    func `an unkeyed endpoint corrects the matched provider from the snapshot`() throws {
        let bundledAzure = ModelCatalogIndex.Entry(
            id: "acme-astra", provider: "azure", name: "Acme Astra",
            contextWindow: 272_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: ["low": "low", "high": "high"],
        )
        let bundledOther = ModelCatalogIndex.Entry(
            id: "acme-astra", provider: "openrouter", name: "Acme Astra",
            contextWindow: 1_050_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil,
        )
        let bundled = ModelCatalogIndex.table([
            (provider: "azure", models: [(id: "acme-astra", entry: bundledAzure)]),
            (provider: "openrouter", models: [(id: "acme-astra", entry: bundledOther)]),
        ])
        let snapshotAzure = ModelCatalogIndex.Entry(
            id: "acme-astra", provider: "azure", name: "Acme Astra",
            contextWindow: 1_050_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil, fromSnapshot: true,
        )
        let snapshot = ModelCatalogIndex.table([
            (provider: "azure", models: [(id: "acme-astra", entry: snapshotAzure)]),
        ])

        let corrected = try #require(ModelCatalogIndex.entry(for: "acme-astra", catalogKey: nil, bundled: bundled, snapshot: snapshot))
        #expect(corrected.fromSnapshot && corrected.provider == "azure")
        #expect(corrected.contextWindow == 1_050_000 && corrected.maxTokens == 128_000)
        #expect(corrected.capabilities.source == "models.dev")
        #expect(corrected.capabilities.catalogProvider == "azure")

        let base = Model(
            id: "acme-astra", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        let resolved = ModelResolver.resolving(base, catalogKey: nil, bundled: bundled, snapshot: snapshot)
        #expect(resolved.contextWindow == 1_050_000 && resolved.maxTokens == 128_000)

        // A keyed account refreshes the same provider's row the same way.
        let keyed = try #require(ModelCatalogIndex.entry(for: "acme-astra", catalogKey: "azure", bundled: bundled, snapshot: snapshot))
        #expect(keyed.fromSnapshot && keyed.contextWindow == 1_050_000 && keyed.maxTokens == 128_000)
        let keyedModel = ModelResolver.resolving(base, catalogKey: "azure", bundled: bundled, snapshot: snapshot)
        #expect(keyedModel.contextWindow == 1_050_000 && keyedModel.maxTokens == 128_000)

        // Matching figures leave the bundled entry's source and identity alone.
        let same = ModelCatalogIndex.Entry(
            id: "acme-astra", provider: "azure", name: "Acme Astra",
            contextWindow: 272_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: ["low": "low", "high": "high"],
        )
        let matching = ModelCatalogIndex.table([
            (provider: "azure", models: [(id: "acme-astra", entry: same)]),
        ])
        let kept = try #require(ModelCatalogIndex.entry(for: "acme-astra", catalogKey: nil, bundled: matching, snapshot: ModelCatalogIndex.table([
            (provider: "azure", models: [(id: "acme-astra", entry: ModelCatalogIndex.Entry(
                id: "acme-astra", provider: "azure", name: "Acme Astra",
                contextWindow: 272_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
                efforts: ["low", "high"], thinkingLevelMap: nil, fromSnapshot: true,
            ))]),
        ])))
        #expect(!kept.fromSnapshot && kept.contextWindow == 272_000)
    }

    @Test
    func `provider pinned limits stay bundled while the other limit refreshes`() throws {
        // github-copilot/gpt-6.2-sol pins its context window but not its reply
        // ceiling in kwwk's own overrides.
        let bundledCopilot = ModelCatalogIndex.Entry(
            id: "gpt-6.2-sol", provider: "github-copilot", name: "GPT-6.2 Sol",
            contextWindow: 400_000, maxTokens: 128_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: ["low": "low", "high": "high"],
        )
        let snapshotCopilot = ModelCatalogIndex.Entry(
            id: "gpt-6.2-sol", provider: "github-copilot", name: "GPT-6.2 Sol",
            contextWindow: 1_050_000, maxTokens: 64_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil, fromSnapshot: true,
        )
        let bundled = ModelCatalogIndex.table([
            (provider: "github-copilot", models: [(id: "gpt-6.2-sol", entry: bundledCopilot)]),
        ])
        let snapshot = ModelCatalogIndex.table([
            (provider: "github-copilot", models: [(id: "gpt-6.2-sol", entry: snapshotCopilot)]),
        ])

        for key in ["github-copilot", nil] as [String?] {
            let merged = try #require(ModelCatalogIndex.entry(for: "gpt-6.2-sol", catalogKey: key, bundled: bundled, snapshot: snapshot))
            #expect(merged.contextWindow == 400_000 && merged.maxTokens == 64_000 && merged.fromSnapshot)
        }

        // A model pinned on both limits keeps its bundled row and source even
        // when models.dev disagrees on both.
        let bundledZai = ModelCatalogIndex.Entry(
            id: "GLM-4.5", provider: "zai", name: "GLM-4.5",
            contextWindow: 131_072, maxTokens: 98_304, acceptsImages: false, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil,
        )
        let snapshotZai = ModelCatalogIndex.Entry(
            id: "GLM-4.5", provider: "zai", name: "GLM-4.5",
            contextWindow: 200_000, maxTokens: 64_000, acceptsImages: false, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil, fromSnapshot: true,
        )
        let pinned = try #require(ModelCatalogIndex.entry(
            for: "glm-4.5", catalogKey: "zai",
            bundled: ModelCatalogIndex.table([(provider: "zai", models: [(id: "glm-4.5", entry: bundledZai)])]),
            snapshot: ModelCatalogIndex.table([(provider: "zai", models: [(id: "glm-4.5", entry: snapshotZai)])]),
        ))
        #expect(!pinned.fromSnapshot && pinned.contextWindow == 131_072 && pinned.maxTokens == 98_304)
    }

    @Test
    func `an unknown relay model keeps the provider defaults`() throws {
        let empty = ModelCatalogIndex.table([])
        let model = Model(
            id: "relay-model", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        #expect(ModelCatalogIndex.entry(for: "relay-model", catalogKey: nil, bundled: empty, snapshot: empty) == nil)
        let resolved = ModelResolver.resolving(model, catalogKey: nil, bundled: empty, snapshot: empty)
        #expect(resolved.contextWindow == 131_072 && resolved.maxTokens == 32_000)
    }
}
