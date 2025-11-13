import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatListFeature {
    @ObservableState
    struct State: Equatable {
        enum Status: Equatable {
            case idle
            case loading
            case error(String)
        }

        var status: Status
        var conversations: IdentifiedArrayOf<ConversationSummary>
        var pendingRequestId: UUID?
        var hasLoadedConversationList: Bool
        var sessionState: SessionState?

        init(
            status: Status = .idle,
            conversations: IdentifiedArrayOf<ConversationSummary> = [],
            pendingRequestId: UUID? = nil,
            hasLoadedConversationList: Bool = false,
            sessionState: SessionState? = nil
        ) {
            self.status = status
            self.conversations = conversations
            self.pendingRequestId = pendingRequestId
            self.hasLoadedConversationList = hasLoadedConversationList
            self.sessionState = sessionState
        }

        var isConnected: Bool {
            sessionState?.isConnected ?? false
        }
    }

    struct ConversationSummary: Equatable, Identifiable, Sendable {
        var id: UUID
        var title: String?
        var createdAt: Date
        var lastActivityAt: Date
        var state: ConversationState

        init(
            id: UUID,
            title: String?,
            createdAt: Date,
            lastActivityAt: Date,
            state: ConversationState
        ) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
            self.state = state
        }

        init(_ dto: ConversationDTO) {
            self.init(
                id: dto.id,
                title: dto.title,
                createdAt: dto.created_at,
                lastActivityAt: dto.last_activity_at,
                state: dto.state
            )
        }
    }

    struct ConversationListResponse: Equatable {
        var requestId: UUID
        var conversations: [ConversationDTO]
    }

    struct ConversationListError: Equatable {
        var requestId: UUID
        var message: String
        var type: String
    }

    enum ConversationEvent: Equatable {
        case created(ConversationSummary?)
        case updated(ConversationSummary)
        case deleted(UUID)
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case load
        case reload
        case sessionConnectivityChanged(SessionState)
        case listResponse(ConversationListResponse)
        case listError(ConversationListError)
        case conversationEvent(ConversationEvent)
        case renameConfirmed(id: UUID, title: String?)
        case deleteConfirmed(id: UUID)
        case _startListRequest(forceLoadingState: Bool)
    }

    @Dependency(\.conversationCommands) var conversationCommands
    @Dependency(\.conversations) var conversations
    @Dependency(\.uuid) var uuid

    private let logger = Logger(label: "ChatListFeature")

    private enum CancelID: Hashable {
        case listRequest
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                guard state.hasLoadedConversationList == false,
                      state.pendingRequestId == nil
                else {
                    return .none
                }
                return requestConversationList(
                    state: &state,
                    forceLoadingState: false
                )

            case .load:
                return requestConversationList(
                    state: &state,
                    forceLoadingState: false
                )

            case .reload:
                state.hasLoadedConversationList = false
                return requestConversationList(
                    state: &state,
                    forceLoadingState: true
                )

            case let .sessionConnectivityChanged(sessionState):
                let wasConnected = state.isConnected
                state.sessionState = sessionState
                let isConnected = state.isConnected

                if isConnected {
                    guard state.pendingRequestId == nil else { return .none }
                    return requestConversationList(state: &state, forceLoadingState: !state.hasLoadedConversationList)
                } else if wasConnected {
                    state.pendingRequestId = nil
                    state.hasLoadedConversationList = false
                    state.status = .idle
                    return .cancel(id: CancelID.listRequest)
                }
                return .none

            case let .listResponse(response):
                guard response.requestId == state.pendingRequestId else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = true
                state.status = .idle
                let summaries = response.conversations
                    .map(ConversationSummary.init)
                    .sorted(by: self.conversationSort)
                state.conversations = IdentifiedArray(uniqueElements: summaries)
                return .none

            case let .listError(error):
                guard error.requestId == state.pendingRequestId
                else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = false
                state.status = .error(error.message)
                return .cancel(id: CancelID.listRequest)

            case let .conversationEvent(event):
                switch event {
                case let .created(summary):
                    guard state.hasLoadedConversationList else {
                        return .none
                    }
                    guard let summary else {
                        state.hasLoadedConversationList = false
                        return requestConversationList(
                            state: &state,
                            forceLoadingState: true
                        )
                    }
                    upsertConversation(summary, into: &state.conversations)
                    return .none

                case let .updated(summary):
                    guard state.hasLoadedConversationList else {
                        return .none
                    }
                    upsertConversation(summary, into: &state.conversations)
                    return .none

                case let .deleted(id):
                    guard state.hasLoadedConversationList else {
                        return .none
                    }
                    state.conversations.remove(id: id)
                    return .none
                }

            case let .renameConfirmed(id, title):
                let normalized: String?
                if let title {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    normalized = trimmed.isEmpty ? nil : trimmed
                } else {
                    normalized = nil
                }
                return .run { _ in
                    try await conversationCommands.rename(id, normalized)
                }

            case let .deleteConfirmed(id):
                return .run { _ in
                    try await conversationCommands.delete(id)
                }

            case let ._startListRequest(forceLoadingState):
                let isConnected = state.isConnected
                let requestId = uuid.next()
                state.pendingRequestId = requestId
                state.hasLoadedConversationList = false
                if forceLoadingState || state.status == .idle {
                    state.status = .loading
                }

                var effects: [Effect<Action>] = []

                if isConnected {
                    let logger = self.logger
                    effects.append(
                        .run { _ in
                            try await conversationCommands.requestList(requestId)
                        } catch: { error, _ in
                            guard (error as? CancellationError) == nil else { return }
                            logger.debug(
                                "conversation_list_request_failed",
                                metadata: ["error": .string(String(describing: error))]
                            )
                        }
                    )
                }

                let conversations = conversations
                effects.append(
                    .run { send in
                        do {
                            let snapshots = try await conversations.listOrderedByActivity()
                            guard Task.isCancelled == false else { return }
                            let dtos = snapshots.map(ConversationDTO.init)
                            await send(
                                .listResponse(
                                    ConversationListResponse(
                                        requestId: requestId,
                                        conversations: dtos
                                    )
                                )
                            )
                        } catch {
                            guard Task.isCancelled == false else { return }
                            let message = "Failed to load chats. Please try again."
                            await send(
                                .listError(
                                    ConversationListError(
                                        requestId: requestId,
                                        message: message,
                                        type: RealtimeEventType.conversationListRequest.rawValue
                                    )
                                )
                            )
                        }
                    }
                    .cancellable(id: CancelID.listRequest, cancelInFlight: true)
                )

                return .merge(effects)
            }
        }
    }

    private func requestConversationList(
        state: inout State,
        forceLoadingState: Bool
    ) -> Effect<Action> {
        .send(._startListRequest(forceLoadingState: forceLoadingState))
    }

    private func upsertConversation(
        _ summary: ConversationSummary,
        into conversations: inout IdentifiedArrayOf<ConversationSummary>
    ) {
        if let index = conversations.index(id: summary.id) {
            conversations[index] = summary
        } else {
            conversations.append(summary)
        }
        conversations.sort(by: self.conversationSort)
    }

    private func conversationSort(
        _ lhs: ConversationSummary,
        _ rhs: ConversationSummary
    ) -> Bool {
        if lhs.lastActivityAt == rhs.lastActivityAt {
            return lhs.createdAt > rhs.createdAt
        }
        return lhs.lastActivityAt > rhs.lastActivityAt
    }
}
