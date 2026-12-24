import ApelinProtocol
import Foundation
import KWWKAI

/// Provider credentials (`OAuthCredentialSource`): keychain or in-memory delivered store.
/// Never travels in argv, env, logs, or session files.
protocol CredentialSource: OAuthCredentialSource {
    func store(_ credentials: OAuthCredentials, for providerID: String) async throws
    func remove(_ providerID: String) async throws
}

enum CredentialProviderID {
    static let anthropicAPIKey = "anthropic-api-key"
    static let anthropicOAuth = "anthropic"
    static let openAICompatible = "openai-compatible"
    static let githubCopilot = "github-copilot"
    static let deepSeek = "deepseek-api-key"
    static let endpointNumbers = 2 ... 99

    static func openAICompatibleEndpoint(_ number: Int) -> String {
        "\(openAICompatible).\(number)"
    }

    static func endpointNumber(_ storeID: String) -> Int? {
        let prefix = openAICompatible + "."
        guard storeID.hasPrefix(prefix), let number = Int(storeID.dropFirst(prefix.count)),
              endpointNumbers.contains(number), openAICompatibleEndpoint(number) == storeID
        else { return nil }
        return number
    }

    static func isOpenAICompatible(_ storeID: String) -> Bool {
        storeID == openAICompatible || endpointNumber(storeID) != nil
    }
}

actor DeliveredCredentialSource: CredentialSource {
    private var entries: [String: OAuthCredentials]
    init(_ entries: [String: OAuthCredentials] = [:]) {
        self.entries = entries
    }

    func providerIds() -> [String] {
        entries.keys.sorted()
    }

    func credentials(for providerId: String) -> OAuthCredentials? {
        entries[providerId]
    }

    func store(_ credentials: OAuthCredentials, for providerID: String) {
        entries[providerID] = credentials
    }

    func remove(_ providerID: String) {
        entries.removeValue(forKey: providerID)
    }
}

/// Kimi device fingerprint stored in keychain credential extras (never `~/.kwwk/kimi-device-id`).
enum KimiIdentity {
    static let deviceIDExtra = "deviceId"

    static func identity(recordedIn credentials: OAuthCredentials?) -> KimiDeviceIdentity {
        if case let .string(recorded)? = credentials?.extras[deviceIDExtra], !recorded.isEmpty {
            return .host(deviceId: recorded)
        }
        return .host(deviceId: newDeviceID())
    }

    static func newDeviceID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func refreshers() -> [any OAuthProvider] {
        OAuthSubscriptions.refreshers(kimiIdentity: .host(deviceId: newDeviceID())) + [DevinOAuthProvider()]
    }

    static func refreshers(for storeID: String, recordedIn credentials: OAuthCredentials? = nil) -> [any OAuthProvider] {
        let base = AgentAccountID.base(of: storeID)
        let providers = OAuthSubscriptions.refreshers(kimiIdentity: identity(recordedIn: credentials)) + [DevinOAuthProvider()]
        guard let provider = providers.first(where: { $0.id == base }) else { return [] }
        if base == storeID { return [provider] }
        return [AccountRefresher(base: provider, id: storeID)]
    }
}

/// OAuthManager indexes refreshers by the exact ID of the credential it reads.
private struct AccountRefresher: OAuthProvider {
    let base: any OAuthProvider
    let id: String
    var name: String { base.name }

    func refresh(_ credentials: OAuthCredentials, using client: HTTPClient) async throws -> OAuthCredentials {
        try await base.refresh(credentials, using: client)
    }

    func apiKey(from credentials: OAuthCredentials, using client: HTTPClient) async throws -> String {
        try await base.apiKey(from: credentials, using: client)
    }
}

/// Expose one account under the ID understood by kwwk. Never fall back to the primary account.
struct AccountAliasedCredentialSource: OAuthCredentialSource {
    let manager: OAuthManager
    let alias: String
    let target: String

    func providerIds() async -> [String] { [alias] }

    func credentials(for providerId: String) async throws -> OAuthCredentials? {
        guard providerId == alias else { return nil }
        return try await manager.credentials(for: target)
    }
}
