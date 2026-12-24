import UIKit

extension UIColor {
    convenience init(light: UIColor, dark: UIColor) {
        self.init { ($0.userInterfaceStyle == .dark ? dark : light).resolvedColor(with: $0) }
    }

    convenience init(hex: Int) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static let lightPage = UIColor(hex: 0xFAFAFA), darkElevated = UIColor(hex: 0x111111)
    static let panelBackground = UIColor(light: UIColor(hex: 0xF2F2F7), dark: .black)
    static let pageBackground = UIColor {
        $0.userInterfaceStyle == .dark ? ($0.userInterfaceLevel == .elevated ? darkElevated : .black) : lightPage
    }

    static let logVerbose = UIColor.systemGray
    static let logVerboseDetail = UIColor.systemGray2
    static let logProblem = UIColor.systemRed
    static let logProblemDetail = UIColor.systemRed.withAlphaComponent(0.7)
    static let logErrorBackground = UIColor.systemRed.withAlphaComponent(0.05)
    static let logCriticalBackground = UIColor.systemRed.withAlphaComponent(0.12)
}

/// How thin a rule is: one physical pixel at the scale the view draws at.
/// Asked of the view and not the main screen, so a second window, an external
/// display or a capture at another scale keeps the hairline it should. A view
/// still being built has no scale yet — the current environment's, then 2,
/// stands in until it is in a hierarchy.
enum Hairline {
    /// One physical pixel where there is no view to ask.
    static var standard: CGFloat { 1 / scale(from: UITraitCollection.current.displayScale) }

    /// One physical pixel in `view`'s own environment.
    static func length(for view: UIView) -> CGFloat {
        1 / scale(from: view.traitCollection.displayScale)
    }

    private static func scale(from candidate: CGFloat) -> CGFloat {
        if candidate > 0 { return candidate }
        let current = UITraitCollection.current.displayScale
        return current > 0 ? current : 2
    }
}
