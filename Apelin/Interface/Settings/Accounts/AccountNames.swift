import ApelinProtocol
import Foundation

extension Notification.Name {
    /// An account was renamed; the provider list and any open detail page read it again.
    static let apelinAccountNamesChanged = Notification.Name("wiki.qaq.apelin.accountNamesChanged")
}

/// The reader's own name for a signed-in account, ported from Luros.
///
/// Apelin signs in one account per provider, so the provider's id is the whole
/// key: no slot number is needed to tell two sign-ins of one provider apart.
enum AccountNames {
    static let maximumLength = 64

    private static func defaultsKey(_ provider: AgentProvider) -> String {
        "accountName.\(provider.rawValue)"
    }

    static func customName(for provider: AgentProvider, defaults: UserDefaults = .standard) -> String? {
        let raw = defaults.string(forKey: defaultsKey(provider))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    static func save(_ name: String?, for provider: AgentProvider, defaults: UserDefaults = .standard) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            defaults.removeObject(forKey: defaultsKey(provider))
        } else {
            defaults.set(String(trimmed.prefix(maximumLength)), forKey: defaultsKey(provider))
        }
        NotificationCenter.default.post(name: .apelinAccountNamesChanged, object: nil)
    }

    static func remove(for provider: AgentProvider, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: defaultsKey(provider)) != nil else { return }
        defaults.removeObject(forKey: defaultsKey(provider))
        NotificationCenter.default.post(name: .apelinAccountNamesChanged, object: nil)
    }

    /// Primary title for an account row or detail screen: the custom name if
    /// set, otherwise the provider's display name.
    static func title(for account: AgentAccount, defaults: UserDefaults = .standard) -> String {
        if let custom = customName(for: account.provider, defaults: defaults) {
            return custom
        }
        return account.provider.displayName
    }

    /// Header in the parameter page: keeps the provider's name beside the
    /// reader's own so the page still says what it edits.
    static func groupTitle(for account: AgentAccount, defaults: UserDefaults = .standard) -> String {
        if let custom = customName(for: account.provider, defaults: defaults) {
            return "\(custom), \(account.provider.displayName)"
        }
        if let label = account.account?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            if account.provider.kind == .openAICompatible {
                return label
            }
            return "\(account.provider.displayName), \(label)"
        }
        return account.provider.displayName
    }
}
