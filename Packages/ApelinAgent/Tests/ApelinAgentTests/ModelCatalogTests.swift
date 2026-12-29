@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import KWWKAI
import Testing

@Suite("built-in model catalog")
struct ModelCatalogTests {
    @Test
    func `a bundled entry fills a model the provider does not describe and provider rows win across providers`() throws {
        let entry = ModelCatalogIndex.Entry(
            id: "acme-pro", provider: "acme", name: "Acme Pro",
            contextWindow: 256_000, maxTokens: 64_000, acceptsImages: true, reasoning: true,
            efforts: ["low", "high"], thinkingLevelMap: nil,
        )
        let other = ModelCatalogIndex.Entry(
            id: "acme-pro", provider: "alpha", name: "Alpha Pro",
            contextWindow: 64_000, maxTokens: 8_000, acceptsImages: false, reasoning: false,
            efforts: [], thinkingLevelMap: nil,
        )
        let bundled = ModelCatalogIndex.table([
            (provider: "acme", models: [(id: "acme-pro", entry: entry)]),
            (provider: "alpha", models: [(id: "acme-pro", entry: other)]),
        ])

        let found = ModelCatalogIndex.entry(for: "cn:acme-pro", catalogKey: "acme", bundled: bundled)
        #expect(found?.provider == "acme" && found?.id == "acme-pro")
        #expect(found?.contextWindow == 256_000 && found?.maxTokens == 64_000)
        #expect(found?.acceptsImages == true && found?.reasoning == true && found?.efforts == ["low", "high"])

        let base = Model(
            id: "cn:acme-pro", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        let adopted = ModelResolver.resolving(base, catalogKey: "acme", bundled: bundled)
        #expect(adopted.contextWindow == 256_000 && adopted.maxTokens == 64_000)
        #expect(adopted.input == [.text, .image] && adopted.reasoning)
        #expect(adopted.api == "openai-completions" && adopted.provider == "openai-compatible" && adopted.baseURL == "https://relay.example/v1")
        let capabilities = try #require(found?.capabilities)
        #expect(capabilities.source == "catalog" && capabilities.catalogProvider == "acme" && capabilities.contextWindow == 256_000 && capabilities.maxTokens == 64_000)
        #expect(capabilities.reasoningEfforts == [.off, .low, .high])

        // An unkeyed endpoint serving a model under the catalog's own exact
        // name keeps what it says about images, while adopting the rest.
        let exact = Model(
            id: "acme-pro", api: "openai-completions", provider: "openai-compatible",
            baseURL: "https://relay.example/v1", input: [.text], contextWindow: 131_072, maxTokens: 32000,
        )
        let exactAdopted = ModelResolver.resolving(exact, catalogKey: nil, bundled: bundled)
        #expect(exactAdopted.input == [.text] && exactAdopted.contextWindow == 256_000 && exactAdopted.maxTokens == 64_000)

        let preferred = ModelCatalogIndex.entry(for: "acme-pro", catalogKey: "acme", bundled: bundled)
        #expect(preferred?.provider == "acme" && preferred?.contextWindow == 256_000)
        let preferredModel = ModelResolver.resolving(base, catalogKey: "acme", bundled: bundled)
        #expect(preferredModel.contextWindow == 256_000 && preferredModel.maxTokens == 64_000 && preferredModel.reasoning && preferredModel.input == [.text, .image])
        let preferredCapabilities = try #require(preferred?.capabilities)
        #expect(preferredCapabilities.source == "catalog" && preferredCapabilities.contextWindow == 256_000 && preferredCapabilities.maxTokens == 64_000)
        #expect(preferredCapabilities.reasoningEfforts == [.off, .low, .high])

        let adoptedParameters = AgentModelParameters(model: adopted)
        #expect(adoptedParameters.limits?.contextWindow == 256_000 && adoptedParameters.limits?.maxOutputTokens == 64_000)
        #expect(adoptedParameters.limits?.reasoning == true && adoptedParameters.reasoningEfforts?.contains(.high) == true)
        #expect(adoptedParameters.wireAPI == "openai-completions")
        let fromEntry = AgentModelParameters(entry: try #require(found))
        #expect(fromEntry.limits?.contextWindow == 256_000 && fromEntry.reasoningEfforts == capabilities.reasoningEfforts)
    }
}
