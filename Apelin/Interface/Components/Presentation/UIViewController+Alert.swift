import AlertController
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
        topmostPresented.present(AlertViewController(title: title, message: message) { context in
            context.addAction(title: dismissTitle) { context.dispose { onDismiss() } }
        }, animated: true)
    }

    @_disfavoredOverload
    func presentNotice(title: String.LocalizationValue, message: String, dismissTitle: String.LocalizationValue = "Dismiss", onDismiss: @escaping () -> Void = {}) {
        presentNotice(title: title, message: String.LocalizationValue(message), dismissTitle: dismissTitle, onDismiss: onDismiss)
    }

    func presentConfirmation(
        title: String.LocalizationValue, message: String.LocalizationValue,
        cancelTitle: String.LocalizationValue = "Cancel", confirmTitle: String.LocalizationValue = "Confirm",
        destructive: Bool = false, onCancel: @escaping () -> Void = {}, onConfirm: @escaping () -> Void,
    ) {
        let presenter = topmostPresented
        let accent = AlertControllerConfiguration.accentColor
        let accentForeground = AlertControllerConfiguration.accentForegroundColor
        var restored = false
        let restore = {
            guard destructive, !restored else { return }
            restored = true
            AlertControllerConfiguration.accentColor = accent
            AlertControllerConfiguration.accentForegroundColor = accentForeground
        }
        if destructive {
            AlertControllerConfiguration.accentColor = .systemRed
            AlertControllerConfiguration.accentForegroundColor = .white
        }
        let alert = AlertViewController(title: title, message: message) { context in
            context.addAction(title: cancelTitle) {
                context.dispose { onCancel() }
            }
            context.addAction(title: confirmTitle, attribute: .accent) {
                context.dispose { onConfirm() }
            }
        }
        presenter.present(alert, animated: true) {
            restore()
        }
        if alert.presentingViewController == nil {
            restore()
        }
    }

    /// Asks a question with any number of actions, the last one in the accent
    /// colour and any destructive action painted in red. For callers whose
    /// choices are more than Cancel and Confirm.
    func presentChoices(
        title: String.LocalizationValue,
        message: String.LocalizationValue,
        actions: [(title: String.LocalizationValue, destructive: Bool, handler: () -> Void)],
    ) {
        let presenter = topmostPresented
        let accent = AlertControllerConfiguration.accentColor
        let accentForeground = AlertControllerConfiguration.accentForegroundColor
        let destructive = actions.contains(where: \.destructive)
        var restored = false
        let restore = {
            guard destructive, !restored else { return }
            restored = true
            AlertControllerConfiguration.accentColor = accent
            AlertControllerConfiguration.accentForegroundColor = accentForeground
        }
        if destructive {
            AlertControllerConfiguration.accentColor = .systemRed
            AlertControllerConfiguration.accentForegroundColor = .white
        }
        let alert = AlertViewController(title: title, message: message) { context in
            for (index, action) in actions.enumerated() {
                if index == actions.count - 1 {
                    context.addAction(title: action.title, attribute: .accent) {
                        context.dispose { action.handler() }
                    }
                } else {
                    context.addAction(title: action.title) {
                        context.dispose { action.handler() }
                    }
                }
            }
        }
        presenter.present(alert, animated: true) {
            restore()
        }
        if alert.presentingViewController == nil {
            restore()
        }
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
        let alert = AlertViewController(title: title, message: message) { context in
            context.addAction(title: "Cancel") { context.dispose() }
            context.addAction(title: "Discard") { context.dispose { onDiscard() } }
            context.addAction(title: "Save", attribute: .accent) { context.dispose { onSave() } }
        }
        topmostPresented.present(alert, animated: true)
    }

    func presentTextInput(
        title: String.LocalizationValue, message: String.LocalizationValue, placeholder: String.LocalizationValue,
        doneTitle: String.LocalizationValue, onConfirm: @escaping @MainActor (String) -> Void,
    ) {
        topmostPresented.present(AlertInputViewController(title: title, message: message, placeholder: placeholder, text: "", doneButtonText: doneTitle, onConfirm: onConfirm), animated: true)
    }
}
