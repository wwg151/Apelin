import SnapKit
import Then
import UIKit

/// The field the conversations' page and the files' page put above their list,
/// ported from Luros: a capsule that holds the magnifier, the text and a clear
/// button that is there whenever there is something to clear. It stays put
/// instead of arriving and leaving with a scroll.
final class SidebarSearchField: UIView {
    var onChange: ((String) -> Void)?

    var text: String {
        get { field.text ?? "" }
        set {
            field.text = newValue
            updateClearButton()
        }
    }

    private let field = UITextField().then {
        $0.borderStyle = .none
        $0.clearButtonMode = .never
        $0.returnKeyType = .search
        $0.autocorrectionType = .no
        $0.autocapitalizationType = .none
        $0.font = UIFont.preferredFont(forTextStyle: .callout)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .label
    }

    private lazy var clearButton = UIButton(type: .system).then {
        $0.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        $0.tintColor = .tertiaryLabel
        $0.accessibilityLabel = String(localized: "Clear Search")
        $0.isHidden = true
        $0.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                text = ""
                onChange?("")
                field.becomeFirstResponder()
            },
            for: .touchUpInside,
        )
    }

    init(placeholder: String.LocalizationValue) {
        super.init(frame: .zero)
        backgroundColor = .secondarySystemFill
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        field.placeholder = String(localized: placeholder)
        field.accessibilityLabel = String(localized: placeholder)
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            updateClearButton()
            onChange?(field.text ?? "")
        }, for: .editingChanged)
        field.addAction(UIAction { [weak self] _ in
            self?.field.resignFirstResponder()
        }, for: .editingDidEndOnExit)

        let magnifier = UIImageView(image: UIImage(systemName: "magnifyingglass")).then {
            $0.tintColor = .secondaryLabel
            $0.contentMode = .scaleAspectFit
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        addSubview(magnifier)
        addSubview(field)
        addSubview(clearButton)
        magnifier.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(12)
            make.centerY.equalToSuperview()
            make.size.equalTo(18)
        }
        field.snp.makeConstraints { make in
            make.leading.equalTo(magnifier.snp.trailing).offset(8)
            make.trailing.equalTo(clearButton.snp.leading).offset(-6)
            make.top.bottom.equalToSuperview().inset(7)
            make.height.greaterThanOrEqualTo(26)
        }
        clearButton.snp.makeConstraints { make in
            make.trailing.equalToSuperview().offset(-8)
            make.centerY.equalToSuperview()
            make.size.equalTo(28)
        }
        heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(placeholder:)")
    }

    private func updateClearButton() {
        clearButton.isHidden = (field.text ?? "").isEmpty
    }
}
