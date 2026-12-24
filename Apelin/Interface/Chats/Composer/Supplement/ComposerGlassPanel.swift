import UIKit

/// The surface both banners above the composer share, matching Luros's panel:
/// a 14 pt continuous card with the composer's material and, before iOS 26,
/// a hairline border.
class ComposerGlassPanel: ComposerSectionView {
    private let material: UIVisualEffectView = {
        let effect: UIVisualEffect = if #available(iOS 26, *) {
            UIGlassEffect()
        } else {
            UIBlurEffect(style: .systemThinMaterial)
        }
        return UIVisualEffectView(effect: effect)
    }()

    @objc override dynamic func initializeViews() {
        super.initializeViews()
        layer.cornerRadius = ComposerMetrics.Radius.lg
        layer.cornerCurve = .continuous
        clipsToBounds = true

        material.isUserInteractionEnabled = false
        material.layer.cornerRadius = ComposerMetrics.Radius.lg
        material.layer.cornerCurve = .continuous
        material.clipsToBounds = true
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(material)
        updateBorder()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorder()
    }

    private func updateBorder() {
        if #available(iOS 26, *) {
            layer.borderWidth = 0
        } else {
            layer.borderWidth = 1 / max(1, UIScreen.main.scale)
            layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        }
    }
}
