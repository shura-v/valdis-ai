import ComposableArchitecture
import Foundation
import Logging
import Vapor

protocol RealtimeEventEmitting: Sendable {
    func sendMessageIgnored(id: UUID) async
    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws
    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws
    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async
    func sendConversationDeleted(
        conversationId: UUID
    ) async
    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async
    func sendError(
        appError: AppError,
        ws: WebSocket?,
        conversationId: UUID?,
        requestId: String?,
        fallbackDetails: [String: String]
    ) async
}

extension WebSocket {
    func emit(
        _ event: any RealtimeEvent,
        logger: Logger,
        metadata: Logger.Metadata = [:]
    ) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        var logMetadata = metadata
        logMetadata["event"] = .string(type(of: event).eventType.rawValue)
        logger.debug("Emitting realtime event", metadata: logMetadata)
        do {
            try await send(payload)
        } catch {
            var errorMetadata = logMetadata
            errorMetadata["error"] = .string(String(describing: error))
            logger.error("Failed to emit realtime event", metadata: errorMetadata)
            throw error
        }
    }

    func emitSilently(
        _ event: any RealtimeEvent,
        logger: Logger,
        metadata: Logger.Metadata = [:]
    ) async {
        do {
            try await emit(event, logger: logger, metadata: metadata)
        } catch {
            // Failure already logged inside `emit`; swallow to avoid cascading errors.
        }
    }
}

final class RealtimeEventEmitter: RealtimeEventEmitting {
    private let socketStore: SocketStore
    private let clientHub: ClientHub
    private let settingsStore: StoreOf<AppSettingsFeature>
    private let logger = Logger(label: "RealtimeEventEmitter")

    init(
        socketStore: SocketStore,
        clientHub: ClientHub,
        settingsStore: StoreOf<AppSettingsFeature>
    ) {
        self.socketStore = socketStore
        self.clientHub = clientHub
        self.settingsStore = settingsStore
    }

    func sendMessageIgnored(id: UUID) async {
        guard await shouldEmit() else { return }
        let event = ConversationItemIgnoredEvent(message_id: id)
        await broadcast(event: event)
    }

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationItemAddedEvent(conversation_id: conversationId, message: dto)
        await broadcast(event: event)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationItemUpdatedEvent(conversation_id: conversationId, message: dto)
        await broadcast(event: event)
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {
        guard await shouldEmit() else { return }
        let event = ConversationUpdatedEvent(conversation_id: dto.id, conversation: dto)
        await broadcast(event: event)
    }

    func sendConversationDeleted(
        conversationId: UUID
    ) async {
        guard await shouldEmit() else { return }
        let event = ConversationDeletedEvent(conversation_id: conversationId)
        await broadcast(event: event)
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {
        guard await shouldEmit() else { return }
        await broadcast(event: event)
    }

    func sendError(
        appError: AppError,
        ws: WebSocket?,
        conversationId: UUID?,
        requestId: String?,
        fallbackDetails: [String: String]
    ) async {
        guard await shouldEmit() else { return }
        let payload = appError.realtimePayload(
            requestID: requestId,
            extraDetails: fallbackDetails
        )
        let event = ErrorEvent(error: payload)
        if let ws {
            try? await ws.emit(
                event,
                logger: logger,
                metadata: ["message": .string(payload.message)]
            )
            return
        }

        guard let conversationId else {
            logger.warning(
                "Dropped realtime error event without target",
                metadata: [
                    "message": .string(payload.message),
                    "details": .string(String(describing: payload.details))
                ]
            )
            return
        }

        let subscribers = await clientHub.subscribers(for: conversationId)
        guard subscribers.isEmpty == false else { return }

        for clientId in subscribers {
            guard let socket = await socketStore.socket(for: clientId) else { continue }
            do {
                try await socket.emit(
                    event,
                    logger: logger,
                    metadata: [
                        "message": .string(payload.message),
                        "clientId": .string(clientId.uuidString),
                        "conversationId": .string(conversationId.uuidString)
                    ]
                )
            } catch {
                await socketStore.remove(id: clientId)
            }
        }
    }

    // MARK: - Private helpers

    private func shouldEmit() async -> Bool {
        await MainActor.run {
            settingsStore.withState(\.isLocalRealtimeServerEnabled)
        }
    }

    private func broadcast(event: any RealtimeEvent) async {
        let sockets = await socketStore.allSockets()
        for (clientId, socket) in sockets {
            do {
                try await socket.emit(
                    event,
                    logger: logger,
                    metadata: ["clientId": .string(clientId.uuidString)]
                )
            } catch {
                await socketStore.remove(id: clientId)
            }
        }
    }
}
