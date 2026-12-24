/// Closed set of wire operations between the app, session host, and workers.
public enum AppOperation: String, Codable, CaseIterable, Sendable {
    case hello
    case toolchainStatus, toolchainCatalog, toolchainSetup, toolchainRemove, toolchainSelfTest, toolchainSetDefault
    case sdkList, sdkImport, sdkRemove
    case environmentAttach, environmentCancel
    case extensionList, projectCreate, projectCheck, projectRename, projectDelete
    case buildStart, buildAttach, buildCancel
    case installPackage, removePackage, installationList, respring, approvalDigestState
    case fileRead, archiveExtract, protectedEditOpen, protectedEditCommit
    case ptyOpen, ptyAttach, ptyResize, ptyClose
    case logStream, crashList, crashOpen, crashSymbolicate
    case confirmLoaded, confirmLoadedAttach, confirmLoadedCancel, captureScreen, readUITree, uiAction
    case devicePasscodeState, devicePasscodeSave, devicePasscodeRemove
    case agentOpen, agentPrompt, agentSteer, agentAbort, agentCompact, agentConfigure, agentApprove, agentUpdatePolicy, agentAttach, agentList, agentClose
    case agentRunCode, agentCredentialImport, agentAccountList, agentSkillList, agentAPIConfiguration
    case agentRewritePrompt
    case agentModelList, agentModelActivate, agentSignIn, agentSignInRespond, agentSignInCancel, agentSignOut
    case toolHostOpen, toolHostClose, toolHostCall
    case gitStatus, gitDiff, gitStage, gitUnstage, gitCommit, gitInit, gitClone, gitCloneInto, gitFetch, gitPull, gitPush
    case gitSettings, gitAuthorSet, gitCredentialSet, gitCredentialRemove, gitRepositoryCreate, gitRepositoryFork
    case gitIssueCreate, gitIssueComment, gitWorkflowList, gitWorkflowRun, gitWorkflowRunList, gitSquash
    case gitRemoteList, gitRemoteSet, gitRemoteRemove, gitResetPreview, gitResetToRemote
    case gitBranches
    case gitBranchCreate
    case gitBranchCheckout
    case gitBranchDelete
    case gitBranchRename
    case gitMerge
    case gitMergeKeepOurs
    case gitMergeAbort
    case gitTagCreate
    case gitTagDelete
    case gitLog
    case gitCommitDetail
    case gitCommitFileDiff
    case gitFileVersions
    case gitRestore
    case gitDeletePaths
    case gitIgnoreAppend
    case gitReset
    case gitStashList
    case gitStashSave
    case gitStashApply
    case gitStashDrop
    case gitStashClear
    case gitBranchList, gitBranchSwitch
    case distributionRepositoryList, distributionRepositoryCreate, distributionRepositoryLink
    case distributionRepositoryUnlink, distributionPublish, distributionPackages, distributionIconStatus, distributionIconPublish, distributionWithdraw, distributionRelease
    case feedbackSend, feedbackRead, feedbackEdit, feedbackStarState, feedbackStar
    case transferExport, transferInspect, transferImport
    case channelStatus, channelSignIn, channelVerifyCode, channelConfigure, channelSignOut, channelSend

    public var domain: OperationDomain {
        switch self {
        case .hello: .hello
        case .toolchainStatus, .toolchainCatalog, .toolchainSetup, .toolchainRemove, .toolchainSelfTest, .toolchainSetDefault: .toolchain
        case .sdkList, .sdkImport, .sdkRemove: .sdk
        case .environmentAttach, .environmentCancel: .environment
        case .extensionList, .projectCreate, .projectCheck, .projectRename, .projectDelete: .project
        case .buildStart, .buildAttach, .buildCancel: .build
        case .installPackage, .removePackage, .installationList, .respring, .approvalDigestState: .install
        case .fileRead, .archiveExtract, .protectedEditOpen, .protectedEditCommit: .files
        case .ptyOpen, .ptyAttach, .ptyResize, .ptyClose: .terminal
        case .logStream, .crashList, .crashOpen, .crashSymbolicate: .logs
        case .confirmLoaded, .confirmLoadedAttach, .confirmLoadedCancel, .captureScreen, .readUITree, .uiAction,
             .devicePasscodeState, .devicePasscodeSave, .devicePasscodeRemove: .diagnostics
        case .agentOpen, .agentPrompt, .agentSteer, .agentAbort, .agentCompact, .agentConfigure, .agentApprove, .agentUpdatePolicy, .agentAttach, .agentList,
             .agentClose, .agentRunCode, .agentCredentialImport, .agentAccountList, .agentSkillList, .agentAPIConfiguration,
             .agentRewritePrompt,
             .agentModelList, .agentModelActivate, .agentSignIn, .agentSignInRespond, .agentSignInCancel, .agentSignOut: .agent
        case .toolHostOpen, .toolHostClose, .toolHostCall: .toolHost
        case .gitStatus, .gitDiff, .gitStage, .gitUnstage, .gitCommit, .gitInit, .gitClone, .gitCloneInto, .gitFetch,
             .gitPull, .gitPush, .gitSettings, .gitAuthorSet, .gitCredentialSet, .gitCredentialRemove, .gitRepositoryCreate,
             .gitRepositoryFork, .gitIssueCreate, .gitIssueComment, .gitWorkflowList, .gitWorkflowRun, .gitWorkflowRunList,
             .gitSquash, .gitRemoteList, .gitRemoteSet, .gitRemoteRemove, .gitResetPreview, .gitResetToRemote,
             .gitBranches,
             .gitBranchCreate,
             .gitBranchCheckout,
             .gitBranchDelete,
             .gitBranchRename,
             .gitMerge,
             .gitMergeKeepOurs,
             .gitMergeAbort,
             .gitTagCreate,
             .gitTagDelete,
             .gitLog,
             .gitCommitDetail,
             .gitCommitFileDiff,
             .gitFileVersions,
             .gitRestore,
             .gitDeletePaths,
             .gitIgnoreAppend,
             .gitReset,
             .gitStashList,
             .gitStashSave,
             .gitStashApply,
             .gitStashDrop,
             .gitStashClear,
             .gitBranchList, .gitBranchSwitch: .git
        case .transferExport, .transferInspect, .transferImport: .transfer
        case .channelStatus, .channelSignIn, .channelVerifyCode, .channelConfigure, .channelSignOut, .channelSend: .channel
        case .distributionRepositoryList, .distributionRepositoryCreate, .distributionRepositoryLink,
             .distributionRepositoryUnlink, .distributionPublish, .distributionPackages, .distributionIconStatus,
             .distributionIconPublish, .distributionWithdraw, .distributionRelease,
             .feedbackSend, .feedbackRead, .feedbackEdit, .feedbackStarState, .feedbackStar: .distribution
        }
    }

    public var requestType: any OperationRequest.Type {
        switch self {
        case .hello: HelloRequest.self
        case .toolchainStatus: ToolchainStatusRequest.self
        case .toolchainCatalog: ToolchainCatalogRequest.self
        case .toolchainSetup: ToolchainSetupRequest.self
        case .toolchainRemove: ToolchainRemoveRequest.self
        case .toolchainSelfTest: ToolchainSelfTestRequest.self
        case .toolchainSetDefault: ToolchainSetDefaultRequest.self
        case .sdkList: SDKListRequest.self
        case .sdkImport: SDKImportRequest.self
        case .sdkRemove: SDKRemoveRequest.self
        case .environmentAttach: EnvironmentAttachRequest.self
        case .environmentCancel: EnvironmentCancelRequest.self
        case .extensionList: ExtensionListRequest.self
        case .projectCreate: ProjectCreateRequest.self
        case .projectCheck: ProjectCheckRequest.self
        case .projectRename: ProjectRenameRequest.self
        case .projectDelete: ProjectDeleteRequest.self
        case .buildStart: BuildStartRequest.self
        case .buildAttach: BuildAttachRequest.self
        case .buildCancel: BuildCancelRequest.self
        case .installPackage: InstallPackageRequest.self
        case .removePackage: RemovePackageRequest.self
        case .installationList: InstallationListRequest.self
        case .respring: RespringRequest.self
        case .approvalDigestState: ApprovalDigestStateRequest.self
        case .fileRead: FileReadRequest.self
        case .archiveExtract: ArchiveExtractRequest.self
        case .protectedEditOpen: ProtectedEditOpenRequest.self
        case .protectedEditCommit: ProtectedEditCommitRequest.self
        case .ptyOpen: PtyOpenRequest.self
        case .ptyAttach: PtyAttachRequest.self
        case .ptyResize: PtyResizeRequest.self
        case .ptyClose: PtyCloseRequest.self
        case .logStream: LogStreamRequest.self
        case .crashList: CrashListRequest.self
        case .crashOpen: CrashOpenRequest.self
        case .crashSymbolicate: CrashSymbolicateRequest.self
        case .confirmLoaded: ConfirmLoadedRequest.self
        case .confirmLoadedAttach: ConfirmLoadedAttachRequest.self
        case .confirmLoadedCancel: ConfirmLoadedCancelRequest.self
        case .captureScreen: CaptureScreenRequest.self
        case .readUITree: ReadUITreeRequest.self
        case .uiAction: UIActionRequest.self
        case .devicePasscodeState: DevicePasscodeStateRequest.self
        case .devicePasscodeSave: DevicePasscodeSaveRequest.self
        case .devicePasscodeRemove: DevicePasscodeRemoveRequest.self
        case .agentOpen: AgentOpenRequest.self
        case .agentPrompt: AgentPromptRequest.self
        case .agentSteer: AgentSteerRequest.self
        case .agentAbort: AgentAbortRequest.self
        case .agentCompact: AgentCompactRequest.self
        case .agentConfigure: AgentConfigureRequest.self
        case .agentApprove: AgentApproveRequest.self
        case .agentUpdatePolicy: AgentUpdatePolicyRequest.self
        case .agentAttach: AgentAttachRequest.self
        case .agentList: AgentListRequest.self
        case .agentClose: AgentCloseRequest.self
        case .agentRunCode: AgentRunCodeRequest.self
        case .agentCredentialImport: AgentCredentialImportRequest.self
        case .agentAccountList: AgentAccountListRequest.self
        case .agentSkillList: AgentSkillListRequest.self
        case .agentAPIConfiguration: AgentAPIConfigurationRequest.self
        case .agentRewritePrompt: AgentRewritePromptRequest.self
        case .agentModelList: AgentModelListRequest.self
        case .agentModelActivate: AgentModelActivateRequest.self
        case .agentSignIn: AgentSignInRequest.self
        case .agentSignInRespond: AgentSignInRespondRequest.self
        case .agentSignInCancel: AgentSignInCancelRequest.self
        case .agentSignOut: AgentSignOutRequest.self
        case .toolHostOpen: ToolHostOpenRequest.self
        case .toolHostClose: ToolHostCloseRequest.self
        case .toolHostCall: ToolHostCallRequest.self
        case .gitStatus: GitStatusRequest.self
        case .gitDiff: GitDiffRequest.self
        case .gitStage: GitStageRequest.self
        case .gitUnstage: GitUnstageRequest.self
        case .gitCommit: GitCommitRequest.self
        case .gitInit: GitInitRequest.self
        case .gitClone: GitCloneRequest.self
        case .gitCloneInto: GitCloneIntoRequest.self
        case .gitFetch: GitFetchRequest.self
        case .gitPull: GitPullRequest.self
        case .gitPush: GitPushRequest.self
        case .gitSettings: GitSettingsRequest.self
        case .gitAuthorSet: GitAuthorSetRequest.self
        case .gitCredentialSet: GitCredentialSetRequest.self
        case .gitCredentialRemove: GitCredentialRemoveRequest.self
        case .gitRepositoryCreate: GitRepositoryCreateRequest.self
        case .gitRepositoryFork: GitRepositoryForkRequest.self
        case .gitIssueCreate: GitIssueCreateRequest.self
        case .gitIssueComment: GitIssueCommentRequest.self
        case .gitWorkflowList: GitWorkflowListRequest.self
        case .gitWorkflowRun: GitWorkflowRunRequest.self
        case .gitWorkflowRunList: GitWorkflowRunListRequest.self
        case .gitSquash: GitSquashRequest.self
        case .gitRemoteList: GitRemoteListRequest.self
        case .gitRemoteSet: GitRemoteSetRequest.self
        case .gitRemoteRemove: GitRemoteRemoveRequest.self
        case .gitResetPreview: GitResetPreviewRequest.self
        case .gitResetToRemote: GitResetToRemoteRequest.self
        case .gitBranches: GitBranchesRequest.self
        case .gitBranchCreate: GitBranchCreateRequest.self
        case .gitBranchCheckout: GitBranchCheckoutRequest.self
        case .gitBranchDelete: GitBranchDeleteRequest.self
        case .gitBranchRename: GitBranchRenameRequest.self
        case .gitMerge: GitMergeRequest.self
        case .gitMergeKeepOurs: GitMergeKeepOursRequest.self
        case .gitMergeAbort: GitMergeAbortRequest.self
        case .gitTagCreate: GitTagCreateRequest.self
        case .gitTagDelete: GitTagDeleteRequest.self
        case .gitLog: GitLogRequest.self
        case .gitCommitDetail: GitCommitDetailRequest.self
        case .gitCommitFileDiff: GitCommitFileDiffRequest.self
        case .gitFileVersions: GitFileVersionsRequest.self
        case .gitRestore: GitRestoreRequest.self
        case .gitDeletePaths: GitDeletePathsRequest.self
        case .gitIgnoreAppend: GitIgnoreAppendRequest.self
        case .gitReset: GitResetRequest.self
        case .gitStashList: GitStashListRequest.self
        case .gitStashSave: GitStashSaveRequest.self
        case .gitStashApply: GitStashApplyRequest.self
        case .gitStashDrop: GitStashDropRequest.self
        case .gitStashClear: GitStashClearRequest.self
        case .gitBranchList: GitBranchListRequest.self
        case .gitBranchSwitch: GitBranchSwitchRequest.self
        case .distributionRepositoryList: DistributionRepositoryListRequest.self
        case .distributionRepositoryCreate: DistributionRepositoryCreateRequest.self
        case .distributionRepositoryLink: DistributionRepositoryLinkRequest.self
        case .distributionRepositoryUnlink: DistributionRepositoryUnlinkRequest.self
        case .distributionPublish: DistributionPublishRequest.self
        case .distributionPackages: DistributionPackagesRequest.self
        case .distributionIconStatus: DistributionIconStatusRequest.self
        case .distributionIconPublish: DistributionIconPublishRequest.self
        case .distributionWithdraw: DistributionWithdrawRequest.self
        case .distributionRelease: DistributionReleaseRequest.self
        case .feedbackSend: FeedbackSendRequest.self
        case .feedbackRead: FeedbackReadRequest.self
        case .feedbackEdit: FeedbackEditRequest.self
        case .feedbackStarState: FeedbackStarStateRequest.self
        case .feedbackStar: FeedbackStarRequest.self
        case .transferExport: TransferExportRequest.self
        case .transferInspect: TransferInspectRequest.self
        case .transferImport: TransferImportRequest.self
        case .channelStatus: ChannelStatusRequest.self
        case .channelSignIn: ChannelSignInRequest.self
        case .channelVerifyCode: ChannelVerifyCodeRequest.self
        case .channelConfigure: ChannelConfigureRequest.self
        case .channelSignOut: ChannelSignOutRequest.self
        case .channelSend: ChannelSendRequest.self
        }
    }
}

public enum OperationDomain: String, Codable, CaseIterable, Sendable {
    case hello, toolchain, sdk, environment, project, build, install, files
    case terminal, logs, diagnostics, agent, toolHost, git, transfer, distribution, channel
}

public protocol OperationRequest: Codable, Sendable {
    associatedtype Response: Codable & Sendable
    static var operation: AppOperation { get }
}

public struct Acknowledged: Codable, Sendable, Equatable {
    public init() {}
}

public struct DescriptorSlot: Codable, Sendable, Equatable {
    public var index: Int
    public init(index: Int) {
        self.index = index
    }
}
