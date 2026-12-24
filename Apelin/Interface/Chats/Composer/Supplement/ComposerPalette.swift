import ApelinProtocol
import UIKit

/// The composer's measures, in one place.
enum ComposerMetrics {
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
    }

    enum Radius {
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let ground: CGFloat = 20
    }

    enum Input {
        /// The text band and the model row beneath it share one card.
        static let minHeight: CGFloat = 68
        static let maxHeight: CGFloat = 260
        static let inset = UIEdgeInsets(top: 10, left: 16, bottom: 6, right: 16)
    }

    enum Send {
        static let diameter: CGFloat = 36
        static let iconSize: CGFloat = 18
    }

    enum Panel {
        static let maxBodyHeight: CGFloat = 200
        static let maxContextBodyHeight: CGFloat = 160
    }
}

/// The colours a composer control takes, resolved per trait collection so a
/// change of appearance repaints without the view asking again.
enum ComposerPalette {
    /// Idle, with something to send.
    static let send = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.29, green: 0.82, blue: 0.49, alpha: 1)
            : UIColor(red: 0.13, green: 0.77, blue: 0.37, alpha: 1)
    }

    /// What the send button shows while a run is going and nothing is typed:
    /// a stop, in the colour of stopping.
    static let stop = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.97, green: 0.44, blue: 0.44, alpha: 1)
            : UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1)
    }

    /// Sent during a run: shown at once, its turn taken later.
    static let queued = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1)
            : UIColor(red: 0.96, green: 0.49, blue: 0, alpha: 1)
    }

    /// Nothing to send, or a send that cannot be taken right now.
    static let inert = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.12)
            : UIColor(white: 0, alpha: 0.06)
    }

    /// A label on a filled control: dark on the light fills, white on the rest.
    static func label(on fill: UIColor) -> UIColor {
        fill.luminance() > 0.6 ? UIColor(white: 0.11, alpha: 1) : .white
    }

    /// The context ring's arc: quiet until the room runs short.
    static func contextLevel(_ fraction: Double) -> UIColor {
        if fraction >= 0.9 { return .systemRed }
        if fraction >= 0.75 { return .systemOrange }
        return .secondaryLabel
    }

    /// The reasoning effort as the sparks' own colour: green where the model
    /// is asked to think least, red where it is asked to think hardest, and
    /// grey when it is asked not to think at all.
    static func effort(_ effort: AgentReasoningEffort) -> UIColor {
        let place: CGFloat
        switch effort {
        case .off: return .tertiaryLabel
        case .minimal: place = 0
        case .low: place = 0.2
        case .medium: place = 0.4
        case .high: place = 0.62
        case .xhigh: place = 0.8
        case .max: place = 1
        }
        return UIColor(hue: (1 - place) / 3, saturation: 0.85, brightness: 0.9, alpha: 1)
    }
}

extension UIColor {
    /// The fill's own brightness, as the eye reads it: what decides which way a
    /// label on it has to go.
    func luminance() -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 0 }
        return 0.299 * red + 0.587 * green + 0.114 * blue
    }
}
