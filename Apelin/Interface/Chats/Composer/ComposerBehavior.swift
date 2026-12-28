import ApelinProtocol
import Foundation

extension Notification.Name {
    static let composerBehaviorChanged = Notification.Name("wiki.qaq.apelin.composerBehaviorChanged")
}

enum ComposerBehavior {
    static let longPasteThreshold = 512
    static let attachmentRangeMB = AgentPromptRequest.attachmentRangeMB
    static var maxAttachmentBytes: Int { attachmentLimitMB << 20 }
    static var attachmentLimitEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "composer.attachmentLimitEnabled") as? Bool ?? false }
        set {
            UserDefaults.standard.set(newValue, forKey: "composer.attachmentLimitEnabled")
            NotificationCenter.default.post(name: .composerBehaviorChanged, object: nil)
        }
    }
    static var attachmentLimitMB: Int {
        get {
            guard attachmentLimitEnabled else { return AgentPromptRequest.defaultAttachmentMB }
            let stored = UserDefaults.standard.object(forKey: "composer.attachmentLimitMB") as? Int
            return stored.flatMap { AgentPromptRequest.attachmentRangeMB.contains($0) ? $0 : nil } ?? AgentPromptRequest.defaultAttachmentMB
        }
        set {
            guard AgentPromptRequest.attachmentRangeMB.contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: "composer.attachmentLimitMB")
            NotificationCenter.default.post(name: .composerBehaviorChanged, object: nil)
        }
    }

    static func attachmentLimitMessage(_ limit: Int = ComposerBehavior.attachmentLimitMB) -> String {
        String(localized: "Send up to 8 files, each no larger than \(limit) MB and no more than 300 MB in total.")
    }

    static var pasteLargeTextContentAsFile: Bool {
        get { UserDefaults.standard.object(forKey: "composer.pasteLargeTextContentAsFile") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "composer.pasteLargeTextContentAsFile")
            NotificationCenter.default.post(name: .composerBehaviorChanged, object: nil)
        }
    }

    static var useConfirmationOnSend: Bool {
        get { UserDefaults.standard.bool(forKey: "composer.useConfirmationOnSend") }
        set {
            UserDefaults.standard.set(newValue, forKey: "composer.useConfirmationOnSend")
            NotificationCenter.default.post(name: .composerBehaviorChanged, object: nil)
        }
    }
}
