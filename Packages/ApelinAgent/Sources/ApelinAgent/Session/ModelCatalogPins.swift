import Foundation

/// Token-limit fields that kwwk's own catalog overrides pin for a
/// provider/model pair.
///
/// The bundled catalog starts from an older pi-mono sync, while the models.dev
/// snapshot is newer and refreshes the figures for every provider. A value
/// kwwk deliberately corrects (for example GitHub Copilot's account context
/// caps) must keep winning over the snapshot. This table records only which
/// fields the overrides set; values still come from kwwk's bundled rows.
/// Generated from kwwk `Scripts/models.overrides.json` at b1d09796.
enum ModelCatalogPins {
    struct Fields: OptionSet, Sendable {
        let rawValue: UInt8

        static let contextWindow = Fields(rawValue: 1 << 0)
        static let maxTokens = Fields(rawValue: 1 << 1)
    }

    static func fields(provider: String, model: String) -> Fields {
        table["\(provider.lowercased())/\(model.lowercased())"] ?? []
    }

    private static let table: [String: Fields] = [
        "github-copilot/claude-fable-5.1": [.contextWindow, .maxTokens],
        "github-copilot/claude-fable-5.2": [.contextWindow, .maxTokens],
        "github-copilot/claude-haiku-4.5": [.contextWindow, .maxTokens],
        "github-copilot/claude-haiku-5.5": [.contextWindow, .maxTokens],
        "github-copilot/claude-opus-4.8": [.contextWindow],
        "github-copilot/claude-opus-5.5": [.contextWindow],
        "github-copilot/claude-opus-5.6": [.contextWindow],
        "github-copilot/claude-sonnet-5": [.contextWindow, .maxTokens],
        "github-copilot/claude-sonnet-5.5": [.contextWindow],
        "github-copilot/claude-sonnet-5.6": [.contextWindow],
        "github-copilot/gemini-4-carbon": [.contextWindow],
        "github-copilot/gemini-4-hydrogen": [.contextWindow],
        "github-copilot/gemini-4-neon": [.contextWindow],
        "github-copilot/gemini-helium": [.contextWindow],
        "github-copilot/gpt-5.3-codex": [.contextWindow],
        "github-copilot/gpt-5.6-luna": [.contextWindow],
        "github-copilot/gpt-5.6-sol": [.contextWindow],
        "github-copilot/gpt-6-astra": [.contextWindow],
        "github-copilot/gpt-6-luna": [.contextWindow],
        "github-copilot/gpt-6-sol": [.contextWindow],
        "github-copilot/gpt-6.1-sol": [.contextWindow],
        "github-copilot/gpt-6.1-terra": [.contextWindow],
        "github-copilot/gpt-6.2-astra": [.contextWindow],
        "github-copilot/gpt-6.2-sol": [.contextWindow],
        "github-copilot/gpt-6.3-astra": [.contextWindow],
        "github-copilot/grok-4.7": [.contextWindow],
        "github-copilot/mai-code-2": [.contextWindow],
        "github-copilot/mai-code-2-flash": [.contextWindow],
        "xai/grok-4.20-0309-non-reasoning": [.contextWindow, .maxTokens],
        "xai/grok-4.20-0309-reasoning": [.contextWindow, .maxTokens],
        "xai/grok-build-0.1": [.contextWindow, .maxTokens],
        "zai/glm-4.5": [.contextWindow, .maxTokens],
        "zai/glm-4.5-air": [.contextWindow, .maxTokens],
        "zai/glm-4.6": [.contextWindow, .maxTokens],
        "zai/glm-5": [.contextWindow, .maxTokens],
        "zai/glm-5.1": [.contextWindow, .maxTokens],
        "zai/glm-5.3-flashx": [.contextWindow, .maxTokens],
    ]
}
