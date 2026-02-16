import ComposableArchitecture
import Foundation

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
        struct DraftAttachmentRef: Equatable, Sendable, Identifiable {
            enum UIStatus: Equatable, Sendable {
                case ready
            }

            var id: UUID
            var status: UIStatus

            init(id: UUID, status: UIStatus = .ready) {
                self.id = id
                self.status = status
            }
        }

        struct ComposerDraft: Equatable, Sendable {
            var text: String
            var attachments: [DraftAttachmentRef]

            init(text: String, attachments: [DraftAttachmentRef] = []) {
                self.text = text
                self.attachments = attachments
            }

            static let empty = ComposerDraft(text: "", attachments: [])
        }

        struct IntakeImageData: Equatable, Sendable {
            var data: Data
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

        var presentedError: String?
        var activeConversationId: UUID?
        var promptMode: PromptMode
        var isSessionConnected: Bool
        var hasRequestedPrimarySync: Bool
        var isFlushInFlight: Bool
        var isSending: Bool
        var pendingSentMessageId: UUID?
        var connectionState: ConnectionState
        var historyPhase: HistoryPhase
        var sessionState: SessionState?
        var sendValidationState: SendValidationState
        var editingMessageId: UUID?
        var editingDraftBackup: ComposerDraft
        var conversationState: ConversationState
        var drafts: [DraftKey: ComposerDraft]
        var shouldClearNewDraftOnAccept: Bool
        var shouldRestoreDraftOnCancel: Bool
        var isGalleryPickerPresented: Bool
        var isFileImporterPresented: Bool
        var isCameraPickerPresented: Bool
        var isAttachmentIntakeInFlight: Bool

        init(
            presentedError: String? = nil,
            activeConversationId: UUID? = nil,
            promptMode: PromptMode = .text,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false,
            isSending: Bool = false,
            pendingSentMessageId: UUID? = nil,
            connectionState: ConnectionState? = nil,
            historyPhase: HistoryPhase = .idle,
            sessionState: SessionState? = nil,
            sendValidationState: SendValidationState = .idle,
            editingMessageId: UUID? = nil,
            editingDraftBackup: String = "",
            conversationState: ConversationState = .idle,
            drafts: [DraftKey: ComposerDraft] = [:],
            shouldClearNewDraftOnAccept: Bool = false,
            shouldRestoreDraftOnCancel: Bool = true,
            isGalleryPickerPresented: Bool = false,
            isFileImporterPresented: Bool = false,
            isCameraPickerPresented: Bool = false,
            isAttachmentIntakeInFlight: Bool = false
        ) {
            self.presentedError = presentedError
            self.activeConversationId = activeConversationId
            self.promptMode = promptMode
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
            self.isSending = isSending
            self.pendingSentMessageId = pendingSentMessageId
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
            self.editingMessageId = editingMessageId
            self.editingDraftBackup = ComposerDraft(text: editingDraftBackup)
            self.conversationState = conversationState
            self.drafts = drafts
            self.shouldClearNewDraftOnAccept = shouldClearNewDraftOnAccept
            self.shouldRestoreDraftOnCancel = shouldRestoreDraftOnCancel
            self.isGalleryPickerPresented = isGalleryPickerPresented
            self.isFileImporterPresented = isFileImporterPresented
            self.isCameraPickerPresented = isCameraPickerPresented
            self.isAttachmentIntakeInFlight = isAttachmentIntakeInFlight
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
        case sendText(String)
        case updateDraft(String)
        case addDraftAttachments([State.DraftAttachmentRef])
        case removeDraftAttachment(UUID)
        case clearDraftAttachments
        case ingestGalleryItems([State.IntakeImageData], skippedCount: Int)
        case ingestCameraCapture(State.IntakeImageData)
        case ingestFileURLs([URL])
        case _intakeCompleted(IntakeReport)
        case cameraButtonTapped
        case galleryButtonTapped
        case attachFileButtonTapped
        case setCameraPickerPresented(Bool)
        case setGalleryPickerPresented(Bool)
        case setFileImporterPresented(Bool)
        case beginEdit(messageId: UUID, draftBackup: String, draft: String)
        case cancelEdit
        case submitEdit(String)
        case stopActiveInference
        case retryActiveInference
        case requestHistory(shouldFlush: Bool)
        case flushBufferedMessages
        case delegate(DelegateAction)
        case sessionEvent(LlmSessionEvent)
        case conversationSnapshotUpdated(ConversationSnapshot)
        case _retryActiveInferenceNoPending
        case _historySyncFinished(UUID, HistorySyncStatus)
        case _startSession(
            conversationId: UUID,
            provider: ProviderSnapshot,
            startup: SessionStartup?
        )
        case _localSubmissionFinished(UUID, [UUID])
        case _serverSubmissionFinished(UUID, [UUID])
        case _flushDeferred(UUID)
        case _flushResolved(UUID)
        case _flushPrepared(UUID, [ConversationItemsCreateEvent.Item])
        case _sendTextValidated(String)
        case _sendTextValidationFailed(String)
        case _editValidated(String)
        case _editValidationFailed(String)
        case _editRequestFailed(String)
        case _localSubmissionFailed(UUID)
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

    enum DraftKey: Hashable, Sendable {
        case existing(UUID)
        case newConversation
    }

    struct IntakeReport: Equatable, Sendable {
        enum Source: Equatable, Sendable {
            case gallery
            case camera
            case fileImporter
        }

        var source: Source
        var added: [State.DraftAttachmentRef]
        var skippedCount: Int
        var draftKey: DraftKey

        init(
            source: Source,
            added: [State.DraftAttachmentRef],
            skippedCount: Int,
            draftKey: DraftKey = .newConversation
        ) {
            self.source = source
            self.added = added
            self.skippedCount = skippedCount
            self.draftKey = draftKey
        }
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
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.promptTemplates) var promptTemplates
    @Dependency(\.tokenCounter) var tokenCounter
    @Dependency(\.appSettings) var appSettings
    @Dependency(\.capabilityStoreDependency) var capabilityStore

    enum CancelID: Hashable {
        case sessionStream
        case flush(UUID)
        case historySync(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce(self.reduce)
    }
}
