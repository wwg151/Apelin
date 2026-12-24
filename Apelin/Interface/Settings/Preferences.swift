import ApelinProtocol
import CoreFoundation
import Foundation

/// What the reader chose for the app as a whole, kept in the device's
/// defaults beside the composer's own behaviour.
enum Preferences {
    /// What the next launch opens.
    enum Launch: String, CaseIterable {
        case lastConversation
        case newChat

        var title: String {
            switch self {
            case .lastConversation: String(localized: "Last Conversation")
            case .newChat: String(localized: "New Chat")
            }
        }
    }

    /// The language the interface is drawn in, ported from Luros.
    ///
    /// A bundle settles its language once, when the process starts, from
    /// `AppleLanguages` in the app's own defaults — the key iOS Settings ▸
    /// Apelin writes for its per-app language. A choice made here is written
    /// to the same key, so the two pages never disagree, and it is what the
    /// next launch opens in: `changes(_:)` says whether that is this one.
    enum Language {
        private static let key = "AppleLanguages"

        /// The language chosen, or nil while the interface follows the system.
        static var chosen: String? {
            UserDefaults.standard.stringArray(forKey: key)?.first
        }

        /// What the row says: the chosen language by the name it calls itself,
        /// or the system's while nothing is chosen.
        static var summary: String {
            guard let chosen else { return String(localized: "Follow System") }
            return name(of: chosen)
        }

        /// The languages this build carries, in the reading order of the
        /// language on screen, each called what it calls itself.
        static var choices: [(code: String, title: String)] {
            var codes: [String] = []
            for code in Bundle.main.localizations where code != "Base" && !codes.contains(code) {
                codes.append(code)
            }
            return codes
                .map { (code: $0, title: name(of: $0)) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }

        /// `zh-Hans` as 简体中文, `ja` as 日本語.
        static func name(of code: String) -> String {
            Locale(identifier: code).localizedString(forIdentifier: code) ?? code
        }

        /// nil follows the system: the key goes, and iOS Settings' own row
        /// reads "Default" again, as this one does.
        static func choose(_ code: String?) {
            if let code {
                UserDefaults.standard.set([code], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
            // `QuietExit` ends the process with `exit`, which never runs the
            // flush a terminated app is given: the choice has to be on disk
            // before the reader can press Quit on the notice that follows.
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        }

        /// Whether a launch would have to start again to show what was just
        /// chosen, and whether anything changed at all. Read *before*
        /// `choose`: following the system changes nothing while the app
        /// already follows it.
        static func changes(_ code: String?) -> Bool {
            guard let code else { return chosen != nil }
            return code != Bundle.main.preferredLocalizations.first
        }
    }

    /// What the next launch opens.
    static var launch: Launch {
        get {
            UserDefaults.standard.string(forKey: "chat.launch")
                .flatMap(Launch.init(rawValue:)) ?? .lastConversation
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "chat.launch") }
    }

    /// Whether a conversation compacts on its own when its context reaches
    /// the threshold below. On unless the reader turns it off.
    static var automaticCompression: Bool {
        get { UserDefaults.standard.object(forKey: "chat.automaticCompression") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "chat.automaticCompression") }
    }

    static let compressionThresholdRange = 0.0 ... 1.0
    static let compressionRetentionRange = 0.10 ... 0.80

    /// The share of the window at which automatic compaction starts.
    static var compressionThreshold: Double {
        get { compressionFraction("chat.compressionThreshold", fallback: 0.75, range: compressionThresholdRange) }
        set { UserDefaults.standard.set(steppedCompressionFraction(newValue, in: compressionThresholdRange), forKey: "chat.compressionThreshold") }
    }

    /// The share of the window's tokens a compaction keeps verbatim.
    static var compressionRetention: Double {
        get { compressionFraction("chat.compressionRetention", fallback: 0.30, range: compressionRetentionRange) }
        set { UserDefaults.standard.set(steppedCompressionFraction(newValue, in: compressionRetentionRange), forKey: "chat.compressionRetention") }
    }

    /// The sliders move in twentieths of the way across their span, so the
    /// stored figure is what the page shows to the percent.
    static func steppedCompressionFraction(_ value: Double, in range: ClosedRange<Double>) -> Double {
        (value.clamped(to: range) * 20).rounded() / 20
    }

    private static func compressionFraction(_ key: String, fallback: Double, range: ClosedRange<Double>) -> Double {
        let stored = UserDefaults.standard.object(forKey: key) as? Double ?? fallback
        return steppedCompressionFraction(stored.isFinite ? stored : fallback, in: range)
    }

    /// `0.75` as "75%", in the reader's locale.
    static func percentText(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Whether the diff wraps its lines or scrolls them sideways.
    static var diffWraps: Bool {
        get { UserDefaults.standard.object(forKey: "git.diffWraps") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "git.diffWraps") }
    }

    /// The text the reader wants every conversation to start under: what the
    /// agent's system prompt carries before anything else. Kept beside the
    /// other settings; a session's open carries it, and so does every prompt
    /// (`forPrompt`), so turning it on or off reaches a chat that is already
    /// open at its next message.
    enum PromptInjection {
        /// What one prompt may carry, as project instructions are capped.
        static let maximumCharacters = 16 * 1024

        static var enabled: Bool {
            get { UserDefaults.standard.bool(forKey: "agent.promptInjection.enabled") }
            set { UserDefaults.standard.set(newValue, forKey: "agent.promptInjection.enabled") }
        }

        static var text: String {
            get { UserDefaults.standard.string(forKey: "agent.promptInjection.text") ?? "" }
            set {
                // Kept as typed: what the page shows must be what was written,
                // and the trim happens where the prompt is made.
                UserDefaults.standard.set(
                    String(newValue.prefix(maximumCharacters)),
                    forKey: "agent.promptInjection.text",
                )
            }
        }

        /// Whether there is anything to inject at all.
        static var isEmpty: Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// What a session's open carries: the text while the switch is on and
        /// something is written, nil otherwise.
        static var wire: String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return enabled && !trimmed.isEmpty ? trimmed : nil
        }

        /// What every prompt carries, to a chat that was already open too:
        /// the text while the switch is on and something is written, "" while
        /// it is off — where `wire` is nil in both cases, and a prompt that
        /// said nothing would leave an open chat under instructions the reader
        /// has turned off.
        static var forPrompt: String {
            wire ?? ""
        }
    }

    /// What every open, prompt and compaction carries to the agent worker:
    /// Settings ▸ Preferences ▸ Context Management as the app has it now.
    static var wire: AgentModelDefaults {
        AgentModelDefaults(
            automaticCompressionThreshold: compressionThreshold,
            automaticCompressionEnabled: automaticCompression,
            compressionRetention: compressionRetention,
        )
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
