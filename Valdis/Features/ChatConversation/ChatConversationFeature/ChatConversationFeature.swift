import ComposableArchitecture
import Foundation

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
        struct EditingMessage: Equatable, Sendable {
            var conversationId: UUID
            var messageId: UUID
        }

        enum ConnectionState: Equatable {
            case idle
            case connecting
            case connected
            case failed
        }

        enum HistoryPhase: Equatable {
            case idle
            case syncing
            case failed(String)
        }

        enum SendValidationState: Equatable {
            case idle
            case validating
            case accepted
            case rejected
        }

        enum EditSubmissionPhase: Equatable {
            case idle
            case validating
            case requestInFlight
        }

        var presentedError: String?
        var presentedAppError: AppError?
        var activeConversationId: UUID?
        var promptMode: PromptMode
        var isSessionConnected: Bool
        var hasRequestedPrimarySync: Bool
        var isFlushInFlight: Bool
        var hasPendingHistorySyncRequest: Bool
        var isSending: Bool
        var shouldCreateServerResponseAfterHistorySync: Bool
        var connectionState: ConnectionState
        var historyPhase: HistoryPhase
        var sessionState: SessionState?
        var sendValidationState: SendValidationState
        var editSubmissionPhase: EditSubmissionPhase
        var pendingSendAttachmentIDs: [UUID]
        var editingMessage: EditingMessage?
        var conversationState: ConversationState
        var activeToolDisplayNames: [String]

        init(
            presentedError: String? = nil,
            presentedAppError: AppError? = nil,
            activeConversationId: UUID? = nil,
            promptMode: PromptMode = .text,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false,
            hasPendingHistorySyncRequest: Bool = false,
            isSending: Bool = false,
            shouldCreateServerResponseAfterHistorySync: Bool = false,
            connectionState: ConnectionState? = nil,
            historyPhase: HistoryPhase = .idle,
            sessionState: SessionState? = nil,
            sendValidationState: SendValidationState = .idle,
            editSubmissionPhase: EditSubmissionPhase = .idle,
            pendingSendAttachmentIDs: [UUID] = [],
            editingMessage: EditingMessage? = nil,
            conversationState: ConversationState = .idle,
            activeToolDisplayNames: [String] = []
        ) {
            self.presentedError = presentedError
            self.presentedAppError = presentedAppError
            self.activeConversationId = activeConversationId
            self.promptMode = promptMode
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
            self.hasPendingHistorySyncRequest = hasPendingHistorySyncRequest
            self.isSending = isSending
            self.shouldCreateServerResponseAfterHistorySync = shouldCreateServerResponseAfterHistorySync
            if let connectionState {
                self.connectionState = connectionState
                if connectionState == .connected {
                    self.isSessionConnected = true
                }
            } else {
                self.connectionState = isSessionConnected ? .connected : .idle
            }
            self.historyPhase = historyPhase
            self.sessionState = sessionState
            self.sendValidationState = sendValidationState
            self.editSubmissionPhase = editSubmissionPhase
            self.pendingSendAttachmentIDs = pendingSendAttachmentIDs
            self.editingMessage = editingMessage
            self.conversationState = conversationState
            self.activeToolDisplayNames = activeToolDisplayNames
        }
    }

    enum DelegateAction: Equatable {
        case requestPrimarySync
        case streamingFinished(UUID)
        case activeConversationCreated(UUID)
    }

    @CasePathable
    enum Action: Equatable {
        case setActiveConversation(UUID?)
        case sendText(String, attachmentIDs: [UUID] = [])
        case updateDraft(String)
        case addAttachments([AttachmentRef])
        case removeAttachment(UUID)
        case clearAttachments
        case beginEdit(
            messageId: UUID,
            draftBackup: String,
            draft: String,
            attachmentIDs: [UUID]
        )
        case cancelEdit
        case submitEdit(text: String, attachmentIDs: [UUID])
        case stopActiveInference
        case retryActiveInference
        case requestHistory(shouldFlush: Bool)
        case requestHistorySync
        case requestHistorySyncForResponseCreate
        case delegate(DelegateAction)
        case sessionEvent(LlmSessionEvent)
        case conversationSnapshotUpdated(ConversationSnapshot)
        case _toolExecutionStatusUpdated([ToolExecutionStatus])
        case _retryActiveInferenceNoPending
        case _historySyncFinished(UUID, HistorySyncStatus)
        case _startSession(
            conversationId: UUID,
            provider: ProviderSnapshot,
            startup: SessionStartup?
        )
        case _localSubmissionFinished(UUID, [UUID])
        case _sendTextValidated(String, provider: ProviderSnapshot, selection: RoleSelectionSnapshot<LLMParams>?)
        case _sendTextValidationFailed(String, appError: AppError? = nil)
        case _editValidated(text: String, attachmentIDs: [UUID], provider: ProviderSnapshot, selection: RoleSelectionSnapshot<LLMParams>?)
        case _editValidationFailed(String, appError: AppError? = nil)
        case _localEditAccepted
        case _editRequestSucceeded
        case _editRequestFailed(String)
        case _localOperationFailed(AppError)
        case _conversationCreationFailed(UUID, String)
        case sessionConnectivityChanged(SessionState)
        case setPromptMode(PromptMode)
    }

    struct SessionStartup: Equatable, Sendable {
        struct Recovery: Equatable, Sendable {
            var conversationId: UUID
        }

        var queueOperations: [ConversationOp]
        var recovery: Recovery?
    }

    @Dependency(\.chatSettings) var chatSettings
    @Dependency(\.chatSelection) var chatSelection
    @Dependency(\.date) var date
    @Dependency(\.uuid) var uuid
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.localMessageFacet) var localMessageFacet
    @Dependency(\.serverBackedMessageFacet) var serverBackedMessageFacet
    @Dependency(\.messages) var messages
    @Dependency(\.conversations) var conversations
    @Dependency(\.history) var history
    @Dependency(\.historySyncStateClient) var historySyncStateClient
    @Dependency(\.promptTemplates) var promptTemplates
    @Dependency(\.tokenCounter) var tokenCounter
    @Dependency(\.appSettings) var appSettings
    @Dependency(\.capabilityStoreDependency) var capabilityStore
    @Dependency(\.toolExecutionStatus) var toolExecutionStatus

    enum CancelID: Hashable {
        case sessionStream
        case historySync(UUID)
        case toolExecutionStatus(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce(self.reduce)
    }
}

extension ChatConversationFeature {
    func serverBackedInferenceOverrides(
        selection: RoleSelectionSnapshot<LLMParams>?,
        useMacInferenceSettings: Bool,
        globalSystemPrompt: String
    ) -> (model: String?, params: LLMParams?, globalSystemPrompt: String?) {
        guard useMacInferenceSettings == false else {
            return (nil, nil, nil)
        }
        return (selection?.resourceID.nonEmpty, selection?.params, globalSystemPrompt)
    }

    @MainActor
    func usesMacInferenceSettingsForServerBacked() -> Bool {
        appSettings().useMacInferenceSettingsForServerBacked
    }
}
