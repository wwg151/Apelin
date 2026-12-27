import ApelinProtocol
#if canImport(UIKit)
import UIKit
#endif

/// The symbol a thought or a call is drawn with, by the tool it names: one
/// per family, so a run reads as what it did rather than as a list of names,
/// as Luros' chat rows do.
enum ToolSymbol {
    static let thought = "🧠"

    #if canImport(UIKit)
    /// Fit a single colour glyph in an icon slot. The row already speaks the
    /// activity, so VoiceOver should not read the emoji too.
    @MainActor
    static func makeIcon() -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: 10.5)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.isAccessibilityElement = false
        return label
    }
    #endif

    static func emoji(for tool: String?) -> String {
        guard let tool, let name = AgentToolName.canonical(tool) else { return "🧰" }
        return switch name {
        case .fileRead:
            "📑"
        case .fileList:
            "📂"
        case .fileGrep, .fileFind:
            "🔍"
        case .fileShow:
            "🖼️"
        case .fileWrite, .fileEdit, .fileCreate:
            "📝"
        case .fileExtract:
            "📦"
        case .shellRun:
            "⚡"
        case .gitStatus, .gitDiff, .gitRemoteList,
             .gitStage, .gitUnstage, .gitCommit, .gitInit,
             .gitFetch, .gitPull, .gitPush, .gitClone,
             .gitSquash, .gitRemoteSet, .gitRemoteRemove, .gitResetToRemote, .gitReadSettings,
             .gitSetAuthor, .gitSaveCredential, .gitRemoveCredential, .gitCreateRepository,
             .gitForkRepository, .gitCreateIssue, .gitCommentIssue, .gitListWorkflows, .gitRunWorkflow,
             .gitListWorkflowRuns:
            "🌿"
        case .projectBuild, .toolchainSelfTest:
            "🔨"
        case .packageInstall, .packageRemove, .packageList, .packagePublish, .packageRelease, .packageConfirmLoaded:
            "📦"
        case .modelList:
            "🧠"
        case .conversationCompact:
            "🗜️"
        case .screenCapture, .screenReadTree, .screenInteract, .deviceRespring:
            "📱"
        case .logRead:
            "📜"
        case .crashList, .crashRead, .crashSymbolicate:
            "⚠️"
        case .memoryList, .memorySave, .memoryDelete:
            "💾"
        case .todoList, .todoWrite:
            "📋"
        case .skillList, .skillRead, .skillSave, .skillRemove:
            "📖"
        case .conversationCreate, .conversationSend, .conversationList, .conversationRead, .conversationStop:
            "🗣️"
        case .webFetch:
            "🌐"
        case .questionAsk: "❓"
        case .notificationSend:
            "🔔"
        case .feedbackSend, .feedbackRead, .feedbackEdit:
            "📨"
        case .templateList, .projectList, .projectCreate, .projectRename, .projectDelete,
             .projectCheckDistribution, .projectSetEnvironment:
            "🗂️"
        case .toolchainList, .sdkList, .toolchainSetup, .sdkImport, .sdkAnalyzeFramework, .sdkReadHeader:
            "🛠️"
        }
    }

    #if canImport(UIKit)
    /// A single `emoji` drawn as an image, for a cell that leads with its
    /// own `UIListContentConfiguration`. Kept in one drawing per glyph.
    @MainActor
    static func image(for emoji: String, side: CGFloat = 22) -> UIImage {
        if let cached = images[emoji] {
            return cached
        }
        let font = UIFont.systemFont(ofSize: side * 0.8)
        let size = (emoji as NSString).size(withAttributes: [.font: font])
        let canvas = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: canvas).image { _ in
            (emoji as NSString).draw(
                at: CGPoint(x: ((side - size.width) / 2).rounded(), y: ((side - size.height) / 2).rounded()),
                withAttributes: [.font: font],
            )
        }.withRenderingMode(.alwaysOriginal)
        images[emoji] = image
        return image
    }

    @MainActor
    private static var images: [String: UIImage] = [:]
    #endif
}

extension ToolSymbol {
    /// Whether every tool the agent can call has its own symbol.
    static var coversEveryTool: Bool {
        AgentToolName.allCases.allSatisfy { emoji(for: $0.rawValue) != "🧰" }
    }
}
