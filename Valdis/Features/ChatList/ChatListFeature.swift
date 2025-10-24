import ComposableArchitecture
import Foundation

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
        var shouldRequestOnConnect: Bool
        var hasLoadedConversationList: Bool
        var isAgentConnected: Bool

        init(
            status: Status = .idle,
            conversations: IdentifiedArrayOf<ConversationSummary> = [],
            pendingRequestId: UUID? = nil,
            shouldRequestOnConnect: Bool = false,
            hasLoadedConversationList: Bool = false,
            isAgentConnected: Bool = false
        ) {
            self.status = status
            self.conversations = conversations
            self.pendingRequestId = pendingRequestId
            self.shouldRequestOnConnect = shouldRequestOnConnect
            self.hasLoadedConversationList = hasLoadedConversationList
            self.isAgentConnected = isAgentConnected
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

    enum AgentAction: Equatable {
        case didOpen
        case didClose
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case load
        case reload
        case agent(AgentAction)
        case listResponse(ConversationListResponse)
        case listError(ConversationListError)
        case conversationEvent(ConversationEvent)
        case renameConfirmed(id: UUID, title: String?)
        case deleteConfirmed(id: UUID)
        case timeout(UUID)
        case _startListRequest(forceLoadingState: Bool, isAgentConnected: Bool)
    }

    @Dependency(\.chatRealtime) var chatRealtime
    @Dependency(\.chatClock) var chatClock
    @Dependency(\.uuid) var uuid

    private enum CancelID: Hashable {
        case listRequest
        case timeout(UUID)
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

            case .agent(.didOpen):
                state.isAgentConnected = true
                guard state.pendingRequestId == nil,
                      (state.shouldRequestOnConnect || state.hasLoadedConversationList == false)
                else {
                    return .none
                }
                return requestConversationList(
                    state: &state,
                    forceLoadingState: false
                )

            case .agent(.didClose):
                state.isAgentConnected = false
                let pending = state.pendingRequestId
                state.pendingRequestId = nil
                state.shouldRequestOnConnect = false
                state.hasLoadedConversationList = false
                state.status = .idle
                var effects: [Effect<Action>] = [
                    .cancel(id: CancelID.listRequest)
                ]
                if let pending {
                    effects.append(.cancel(id: CancelID.timeout(pending)))
                }
                return .merge(effects)

            case let .listResponse(response):
                guard response.requestId == state.pendingRequestId else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = true
                state.shouldRequestOnConnect = false
                state.status = .idle
                let summaries = response.conversations
                    .map(ConversationSummary.init)
                    .sorted(by: self.conversationSort)
                state.conversations = IdentifiedArray(uniqueElements: summaries)
                return .cancel(id: CancelID.timeout(response.requestId))

            case let .listError(error):
                guard error.type == RealtimeEventType.conversationListRequest.rawValue,
                      error.requestId == state.pendingRequestId
                else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = false
                state.status = .error(error.message)
                return .merge([
                    .cancel(id: CancelID.timeout(error.requestId)),
                    .cancel(id: CancelID.listRequest)
                ])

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
                    await MainActor.run {
                        chatRealtime.send(
                            ConversationRenameRequestEvent(
                                conversation_id: id,
                                title: normalized
                            )
                        )
                    }
                }

            case let .deleteConfirmed(id):
                return .run { _ in
                    await MainActor.run {
                        chatRealtime.send(
                            ConversationDeleteRequestEvent(conversation_id: id)
                        )
                    }
                }

            case let .timeout(requestId):
                guard state.pendingRequestId == requestId else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = false
                state.status = .error("Failed to load chats. Please try again.")
                return .cancel(id: CancelID.listRequest)

            case let ._startListRequest(forceLoadingState, isAgentConnected):
                state.isAgentConnected = isAgentConnected
                if state.isAgentConnected == false {
                    state.shouldRequestOnConnect = true
                    if forceLoadingState || state.status == .idle {
                        state.status = .loading
                    }
                    if let pending = state.pendingRequestId {
                        state.pendingRequestId = nil
                        state.hasLoadedConversationList = false
                        return .merge([
                            .cancel(id: CancelID.timeout(pending)),
                            .cancel(id: CancelID.listRequest)
                        ])
                    }
                    return .cancel(id: CancelID.listRequest)
                }

                let previousPending = state.pendingRequestId
                let requestId = uuid()
                state.pendingRequestId = requestId
                state.shouldRequestOnConnect = false
                state.status = .loading

                var effects: [Effect<Action>] = []
                if let previousPending {
                    effects.append(.cancel(id: CancelID.timeout(previousPending)))
                }

                effects.append(
                    .run { _ in
                        await MainActor.run {
                            chatRealtime.send(
                                ConversationListRequestEvent(request_id: requestId)
                            )
                        }
                    }
                    .cancellable(id: CancelID.listRequest, cancelInFlight: true)
                )

                effects.append(
                    .run { send in
                        try await chatClock.sleep(.seconds(10))
                        await send(.timeout(requestId))
                    }
                    .cancellable(id: CancelID.timeout(requestId))
                )

                return .merge(effects)
            }
        }
    }

    private func requestConversationList(
        state: inout State,
        forceLoadingState: Bool
    ) -> Effect<Action> {
        .run { send in
            let connectionState = await MainActor.run { chatRealtime.connectionState() }
            await send(
                ._startListRequest(
                    forceLoadingState: forceLoadingState,
                    isAgentConnected: connectionState == .connected
                )
            )
        }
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
