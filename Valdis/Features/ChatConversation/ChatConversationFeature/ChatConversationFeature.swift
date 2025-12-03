import ComposableArchitecture
import Foundation

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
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

        struct BufferedMessage: Equatable {
            var id: UUID
            var conversationId: UUID
            var payload: ConversationItemsCreateEvent.Item
            var order: Int
            var createdAt: Date
        }

        var presentedError: String?
        var activeConversationId: UUID?
        var bufferedMessages: [UUID: BufferedMessage]
        var promptMode: PromptMode
        var nextBufferedOrder: Int
        var isSessionConnected: Bool
        var hasRequestedPrimarySync: Bool
        var isFlushInFlight: Bool
        var isSending: Bool
        var connectionState: ConnectionState
        var historyPhase: HistoryPhase
        var sessionState: SessionState?
        var lastSentMessageId: UUID?
        var isHistoryTransportBlocked: Bool
        var isHistoryManualRetryInFlight: Bool

        init(
            presentedError: String? = nil,
            activeConversationId: UUID? = nil,
            bufferedMessages: [UUID: BufferedMessage] = [:],
            promptMode: PromptMode = .text,
            nextBufferedOrder: Int = 0,
            isSessionConnected: Bool = false,
            hasRequestedPrimarySync: Bool = false,
            isFlushInFlight: Bool = false,
            isSending: Bool = false,
            connectionState: ConnectionState? = nil,
            historyPhase: HistoryPhase = .idle,
            sessionState: SessionState? = nil,
            lastSentMessageId: UUID? = nil,
            isHistoryTransportBlocked: Bool = false,
            isHistoryManualRetryInFlight: Bool = false
        ) {
            self.presentedError = presentedError
            self.activeConversationId = activeConversationId
            self.bufferedMessages = bufferedMessages
            self.promptMode = promptMode
            self.nextBufferedOrder = nextBufferedOrder
            self.isSessionConnected = isSessionConnected
            self.hasRequestedPrimarySync = hasRequestedPrimarySync
            self.isFlushInFlight = isFlushInFlight
            self.isSending = isSending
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
            self.lastSentMessageId = lastSentMessageId
            self.isHistoryTransportBlocked = isHistoryTransportBlocked
            self.isHistoryManualRetryInFlight = isHistoryManualRetryInFlight
        }
    }

    enum DelegateAction: Equatable {
        case requestPrimarySync
    }

    @CasePathable
    enum Action: Equatable {
        case setActiveConversation(UUID?)
        case sendText(String)
        case retryActiveInference
        case retryHistorySync
        case requestHistory(shouldFlush: Bool)
        case flushBufferedMessages
        case delegate(DelegateAction)
        case sessionEvent(LlmSessionEvent)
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
        case _pruneBuffered(UUID, [UUID])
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

    enum CancelID: Hashable {
        case sessionStream
        case flush(UUID)
        case historySync(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce(self.reduce)
    }
}
