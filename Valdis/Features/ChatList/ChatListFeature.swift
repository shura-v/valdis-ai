import ComposableArchitecture
import Foundation
import Logging

enum ChatListFeatureCopy {
    static let transportRetryGuidance =
        "Chat list sync is blocked. Lower the realtime payload limit in provider setup and try again."
}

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
        var pendingRequestId: UUID?
        var hasLoadedConversationList: Bool
        var sessionState: SessionState?
        var regeneratingTitleIds: Set<UUID>
        var isTransportBlocked: Bool
        var isManualTransportRetryInFlight: Bool

        init(
            status: Status = .idle,
            pendingRequestId: UUID? = nil,
            hasLoadedConversationList: Bool = false,
            sessionState: SessionState? = nil,
            regeneratingTitleIds: Set<UUID> = [],
            isTransportBlocked: Bool = false,
            isManualTransportRetryInFlight: Bool = false
        ) {
            self.status = status
            self.pendingRequestId = pendingRequestId
            self.hasLoadedConversationList = hasLoadedConversationList
            self.sessionState = sessionState
            self.regeneratingTitleIds = regeneratingTitleIds
            self.isTransportBlocked = isTransportBlocked
            self.isManualTransportRetryInFlight = isManualTransportRetryInFlight
        }

        var isConnected: Bool {
            sessionState?.isConnected ?? false
        }
    }

    struct ConversationListResponse: Equatable {
        var requestId: UUID
        var conversations: [ConversationDTO]
        var hasMore: Bool

        init(
            requestId: UUID,
            conversations: [ConversationDTO],
            hasMore: Bool = false
        ) {
            self.requestId = requestId
            self.conversations = conversations
            self.hasMore = hasMore
        }
    }

    struct ConversationListError: Equatable {
        var requestId: UUID
        var message: String
        var type: String
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case load
        case reload
        case sessionConnectivityChanged(SessionState)
        case listResponse(ConversationListResponse)
        case listError(ConversationListError)
        case renameConfirmed(id: UUID, title: String?)
        case deleteConfirmed(id: UUID)
        case regenerateTitle(id: UUID)
        case _titleGenerationFinished(id: UUID)
        case _startListRequest(forceLoadingState: Bool)
        case transportDisconnected
        case transportReconnected
        case retryTransport
    }

    @Dependency(\.conversationCommands) var conversationCommands
    @Dependency(\.conversations) var conversations
    @Dependency(\.conversationTitleGenerator) var conversationTitleGenerator
    @Dependency(\.uuid) var uuid
    @Dependency(\.sessionPolicy) var sessionPolicy: SessionPolicy

    private let logger = Logger(label: "ChatListFeature")

    private enum CancelID: Hashable {
        case listRequest
        case titleGeneration(UUID)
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
                let isFinalChunk = response.hasMore == false
                state.hasLoadedConversationList = true
                if isFinalChunk {
                    state.pendingRequestId = nil
                    state.status = .idle
                    if state.isManualTransportRetryInFlight {
                        state.isTransportBlocked = false
                        state.isManualTransportRetryInFlight = false
                    }
                } else {
                    state.status = .loading
                }
                let conversations = self.conversations
                let logger = self.logger
                return .run { _ in
                    do {
                        try await conversations.importConversations(response.conversations)
                    } catch {
                        logger.error(
                            "conversation_list_import_failed",
                            metadata: [
                                "requestId": .string(response.requestId.uuidString),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                }

            case let .listError(error):
                guard error.requestId == state.pendingRequestId
                else {
                    return .none
                }
                state.pendingRequestId = nil
                state.hasLoadedConversationList = false
                state.status = .error(error.message)
                state.isManualTransportRetryInFlight = false
                return .cancel(id: CancelID.listRequest)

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

            case let .regenerateTitle(id):
                guard state.regeneratingTitleIds.isEmpty else {
                    return .none
                }
                state.regeneratingTitleIds.insert(id)
                return .run { send in
                    await conversationTitleGenerator.generate(id, true)
                    await send(._titleGenerationFinished(id: id))
                } catch: { _, send in
                    await send(._titleGenerationFinished(id: id))
                }
                .cancellable(id: CancelID.titleGeneration(id))

            case let ._titleGenerationFinished(id):
                state.regeneratingTitleIds.remove(id)
                return .cancel(id: CancelID.titleGeneration(id))

            case let ._startListRequest(forceLoadingState):
                let isManualRetry = state.isManualTransportRetryInFlight
                guard state.isTransportBlocked == false || isManualRetry else {
                    logger.debug("conversation_list_request_blocked_transport")
                    return .none
                }
                let isConnected = state.isConnected
                let requestId = uuid.next()
                state.pendingRequestId = requestId
                state.hasLoadedConversationList = false
                if forceLoadingState || state.status == .idle {
                    state.status = .loading
                }

                let shouldStreamFromRemote = isConnected
                let payloadLimitBytes = state.sessionState?.provider?.resolvedRealtimePayloadLimitBytes
                    ?? sessionPolicy.realtimePayloadLimitBytes

                var effects: [Effect<Action>] = []

                if shouldStreamFromRemote {
                    let logger = self.logger
                    effects.append(
                        .run { _ in
                            try await conversationCommands.requestList(
                                requestId,
                                payloadLimitBytes
                            )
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
                                        conversations: dtos,
                                        hasMore: shouldStreamFromRemote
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

            case .transportDisconnected:
                if state.isTransportBlocked {
                    if state.isManualTransportRetryInFlight {
                        state.status = .error(ChatListFeatureCopy.transportRetryGuidance)
                        state.isManualTransportRetryInFlight = false
                    }
                    state.pendingRequestId = nil
                    state.hasLoadedConversationList = false
                    return .cancel(id: CancelID.listRequest)
                }
                state.isTransportBlocked = true
                state.pendingRequestId = nil
                state.hasLoadedConversationList = false
                if state.isManualTransportRetryInFlight {
                    state.status = .error(ChatListFeatureCopy.transportRetryGuidance)
                } else {
                    state.status = .idle
                }
                state.isManualTransportRetryInFlight = false
                return .cancel(id: CancelID.listRequest)

            case .transportReconnected:
                guard state.isTransportBlocked else { return .none }
                state.isTransportBlocked = false
                state.isManualTransportRetryInFlight = false
                return .none

            case .retryTransport:
                guard state.isTransportBlocked else { return .none }
                guard state.isManualTransportRetryInFlight == false else { return .none }
                state.isManualTransportRetryInFlight = true
                return requestConversationList(
                    state: &state,
                    forceLoadingState: false
                )
            }
        }
    }

    private func requestConversationList(
        state: inout State,
        forceLoadingState: Bool
    ) -> Effect<Action> {
        guard state.isTransportBlocked == false || state.isManualTransportRetryInFlight else { return .none }
        return .send(._startListRequest(forceLoadingState: forceLoadingState))
    }
}
