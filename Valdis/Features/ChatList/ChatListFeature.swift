import ComposableArchitecture
import Foundation
import Logging

enum ChatListFeatureCopy {
    static let listLoadFailure = "Failed to load chats. Please try again."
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

        var shouldSyncConversations: Bool {
            sessionState?.conversationAuthority?.isServerBacked == true && isConnected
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
        case titleRegenerationFailed(id: UUID, message: String)
        case _titleGenerationFinished(id: UUID)
        case _clearErrorIfMatching(message: String)
        case _startListRequest(forceLoadingState: Bool)
        case transportDisconnected
        case transportReconnected
        case retryTransport
    }

    @Dependency(\.conversationCommands) var conversationCommands
    @Dependency(\.conversations) var conversations
    @Dependency(\.uuid) var uuid
    @Dependency(\.sessionPolicy) var sessionPolicy: SessionPolicy
    @Dependency(\.realtimeBlocks) var realtimeBlocks
    @Dependency(\.continuousClock) var clock

    private let logger = Logger(label: "ChatListFeature")

    private enum CancelID: Hashable {
        case listRequest
        case titleGeneration(UUID)
        case errorDismiss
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
                    let requestEffect = requestConversationList(
                        state: &state,
                        forceLoadingState: !state.hasLoadedConversationList
                    )
                    return requestEffect
                } else if wasConnected {
                    state.pendingRequestId = nil
                    state.hasLoadedConversationList = false
                    state.status = .idle
                    return .merge(
                        .cancel(id: CancelID.listRequest)
                    )
                }
                return .none

            case let .listResponse(response):
                guard response.requestId == state.pendingRequestId else {
                    return .none
                }
                state.hasLoadedConversationList = true
                state.pendingRequestId = nil
                state.status = .idle
                if state.isManualTransportRetryInFlight {
                    state.isTransportBlocked = false
                    state.isManualTransportRetryInFlight = false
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
                let conversations = self.conversations
                let conversationCommands = self.conversationCommands
                let logger = self.logger
                return .run { _ in
                    do {
                        _ = try await conversations.rename(id, normalized)
                    } catch {
                        logger.error(
                            "local_conversation_rename_failed",
                            metadata: [
                                "conversationId": .string(id.uuidString),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                    try await conversationCommands.rename(id, normalized)
                }

            case let .deleteConfirmed(id):
                let logger = self.logger
                return .run { _ in
                    do {
                        try await conversationCommands.delete(id)
                    } catch {
                        logger.error(
                            "conversation_delete_failed",
                            metadata: [
                                "conversationId": .string(id.uuidString),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                }

            case let .regenerateTitle(id):
                guard let sessionState = state.sessionState else { return .none }
                if sessionState.conversationAuthority?.isServerBacked == true {
                    return .run { _ in
                        _ = try await conversationCommands.regenerateTitle(id, true)
                    }
                }
                guard state.regeneratingTitleIds.isEmpty else {
                    return .none
                }
                state.regeneratingTitleIds.insert(id)
                return .run { send in
                    _ = try await conversationCommands.regenerateTitle(id, true)
                    await send(._titleGenerationFinished(id: id))
                } catch: { _, send in
                    await send(._titleGenerationFinished(id: id))
                }
                .cancellable(id: CancelID.titleGeneration(id))

            case let .titleRegenerationFailed(_, message):
                state.status = .error(message)
                return .run { [message, clock = self.clock] send in
                    try await clock.sleep(for: .seconds(2))
                    await send(._clearErrorIfMatching(message: message))
                }
                .cancellable(id: CancelID.errorDismiss, cancelInFlight: true)

            case let ._clearErrorIfMatching(message):
                if case .error(let current) = state.status, current == message {
                    state.status = .idle
                }
                return .none

            case let ._titleGenerationFinished(id):
                state.regeneratingTitleIds.remove(id)
                return .cancel(id: CancelID.titleGeneration(id))

            case let ._startListRequest(forceLoadingState):
                guard state.shouldSyncConversations else { return .none }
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

                var effects: [Effect<Action>] = []

                if shouldStreamFromRemote {
                    let logger = self.logger
                    effects.append(
                        .run { _ in
                            try await conversationCommands.requestList(requestId)
                        } catch: { error, send in
                            guard (error as? CancellationError) == nil else { return }
                            logger.debug(
                                "conversation_list_request_failed",
                                metadata: ["error": .string(String(describing: error))]
                            )
                            guard Task.isCancelled == false else { return }
                            await send(
                                .listError(
                                    ConversationListError(
                                        requestId: requestId,
                                        message: ChatListFeatureCopy.listLoadFailure,
                                        type: RealtimeEventType.conversationListRequest.rawValue
                                    )
                                )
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
                            if shouldStreamFromRemote {
                                try await conversations.importConversations(dtos)
                            }
                        } catch {
                            guard Task.isCancelled == false else { return }
                            await send(
                                .listError(
                                    ConversationListError(
                                        requestId: requestId,
                                        message: ChatListFeatureCopy.listLoadFailure,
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
                guard state.shouldSyncConversations else {
                    state.isTransportBlocked = false
                    state.isManualTransportRetryInFlight = false
                    return .none
                }
                if state.isTransportBlocked {
                    if state.isManualTransportRetryInFlight {
                        state.status = .error(ChatListFeatureCopy.listLoadFailure)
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
                    state.status = .error(ChatListFeatureCopy.listLoadFailure)
                } else {
                    state.status = .idle
                }
                state.isManualTransportRetryInFlight = false
                return .cancel(id: CancelID.listRequest)

            case .transportReconnected:
                guard state.shouldSyncConversations else { return .none }
                guard state.isTransportBlocked else { return .none }
                state.isTransportBlocked = false
                state.isManualTransportRetryInFlight = false
                return .none

            case .retryTransport:
                guard state.shouldSyncConversations else { return .none }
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
        guard state.shouldSyncConversations else { return .none }
        guard state.isTransportBlocked == false || state.isManualTransportRetryInFlight else { return .none }
        guard let provider = state.sessionState?.provider else { return .none }
        let realtimeBlocks = realtimeBlocks
        let logger = logger
        return .run { send in
            let isBlocked = await realtimeBlocks.isBlockedConversationList()
            guard isBlocked == false else {
                logger.debug(
                    "conversation_list_request_blocked",
                    metadata: [
                        "providerId": .string(provider.id.uuidString.lowercased()),
                        "baseURL": .string(provider.baseURL)
                    ]
                )
                return
            }
            await send(._startListRequest(forceLoadingState: forceLoadingState))
        }
    }
}
