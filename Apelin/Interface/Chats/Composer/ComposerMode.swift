import ApelinProtocol
import UIKit

/// What a run is allowed to do, as the pill under the composer sets it: the
/// wire type itself, with the composer's own naming for it.
typealias ComposerMode = AgentRunMode

extension ComposerMode {
    /// The word the pill draws.
    var pillTitle: String {
        switch self {
        case .plan: String(localized: "Run Mode Plan")
        case .build: String(localized: "Run Mode Build")
        case .auto: String(localized: "Run Mode Auto")
        }
    }

    /// The pill's fill and label, by what the run is allowed to do.
    var pillColors: (fill: UIColor, label: UIColor) {
        switch self {
        case .plan: (UIColor.systemBlue.withAlphaComponent(0.18), .systemBlue)
        case .build: (UIColor.systemGreen.withAlphaComponent(0.18), .systemGreen)
        case .auto: (UIColor.systemRed.withAlphaComponent(0.18), .systemRed)
        }
    }
}

/// Where the pill's setting is kept: one entry per conversation, read fresh by
/// each run so a change lands on the next message rather than the one being
/// answered, and never carried into another conversation.
enum ComposerModeStore {
    private static let seedKey = "composer.mode"

    private static func key(for id: UUID) -> String {
        "composer.mode.conversation." + id.uuidString
    }

    /// The mode a run in `id` goes out with. Nil — no conversation on screen
    /// yet — is only ever asked by the pill as it is built, and starts afresh.
    static func mode(for id: UUID?) -> ComposerMode {
        guard let id else { return .build }
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: key(for: id)),
           let mode = ComposerMode(rawValue: raw)
        {
            return mode
        }
        let seed = defaults.string(forKey: seedKey).flatMap(ComposerMode.init(rawValue:)) ?? .build
        defaults.set(seed.rawValue, forKey: key(for: id))
        return seed
    }

    static func set(_ mode: ComposerMode, for id: UUID?) {
        guard let id else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: key(for: id))
    }
}
