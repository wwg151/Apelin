import ApelinProtocol
import Foundation

/// What the reader chose for the app as a whole, kept in the device's
/// defaults beside the composer's own behaviour.
enum Preferences {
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
