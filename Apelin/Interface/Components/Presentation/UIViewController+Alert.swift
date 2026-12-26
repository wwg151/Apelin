import UIKit

extension UIViewController {
    var topmostPresented: UIViewController {
        var top = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    func presentNotice(title: String.LocalizationValue, message: String.LocalizationValue, dismissTitle: String.LocalizationValue = "Dismiss", onDismiss: @escaping () -> Void = {}) {
        presentNotice(title: title, message: String(localized: message), dismissTitle: dismissTitle, onDismiss: onDismiss)
    }

    @_disfavoredOverload
    func presentNotice(title: String.LocalizationValue, message: String, dismissTitle: String.LocalizationValue = "Dismiss", onDismiss: @escaping () -> Void = {}) {
        let alert = UIAlertController(
            title: String(localized: title),
            message: message.isEmpty ? nil : message,
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: String(localized: dismissTitle), style: .cancel) { _ in
            onDismiss()
        })
        topmostPresented.present(alert, animated: true)
    }

    func presentConfirmation(
        title: String.LocalizationValue, message: String.LocalizationValue,
        cancelTitle: String.LocalizationValue = "Cancel", confirmTitle: String.LocalizationValue = "Confirm",
        destructive: Bool = false, onCancel: @escaping () -> Void = {}, onConfirm: @escaping () -> Void,
    ) {
        let messageText = String(localized: message)
        let alert = UIAlertController(
            title: String(localized: title),
            message: messageText.isEmpty ? nil : messageText,
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: String(localized: cancelTitle), style: .cancel) { _ in
            onCancel()
        })
        let confirm = UIAlertAction(
            title: String(localized: confirmTitle),
            style: destructive ? .destructive : .default,
        ) { _ in
            onConfirm()
        }
        alert.addAction(confirm)
        if !destructive {
            alert.preferredAction = confirm
        }
        topmostPresented.present(alert, animated: true)
    }

    /// Asks about a changed file that is about to be closed: stay on the
    /// page, drop the edit, or write it first. A separate helper because the
    /// usual confirmation carries two actions, and window dismissal is not a
    /// choice here.
    func presentUnsavedChanges(
        title: String.LocalizationValue,
        message: String.LocalizationValue,
        onDiscard: @escaping () -> Void,
        onSave: @escaping () -> Void,
    ) {
        let alert = UIAlertController(
            title: String(localized: title), message: String(localized: message), preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { _ in
            onDiscard()
        })
        let save = UIAlertAction(title: String(localized: "Save"), style: .default) { _ in
            onSave()
        }
        alert.addAction(save)
        alert.preferredAction = save
        topmostPresented.present(alert, animated: true)
    }

    func presentTextInput(
        title: String.LocalizationValue, message: String.LocalizationValue, placeholder: String.LocalizationValue,
        text: String = "", doneTitle: String.LocalizationValue,
        onConfirm: @escaping @MainActor (String) -> Void,
    ) {
        let messageText = String(localized: message)
        let placeholderText = String(localized: placeholder)
        let alert = UIAlertController(
            title: String(localized: title),
            message: messageText.isEmpty ? nil : messageText,
            preferredStyle: .alert,
        )
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholderText
            field.clearButtonMode = .whileEditing
            field.accessibilityLabel = placeholderText
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        let confirm = UIAlertAction(title: String(localized: doneTitle), style: .default) { [weak alert] _ in
            MainActor.assumeIsolated {
                onConfirm(alert?.textFields?.first?.text ?? "")
            }
        }
        alert.addAction(confirm)
        alert.preferredAction = confirm
        topmostPresented.present(alert, animated: true)
    }
}
