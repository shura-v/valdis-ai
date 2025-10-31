import ComposableArchitecture
import Foundation
import Logging
import Vapor

protocol RealtimeEventEmitting: Sendable {
    func sendMessageIgnored(id: UUID, connectionId: UUID) async
    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws
    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws
    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async
    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding: UUID?
    ) async
    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String: String]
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
    private let settingsStore: StoreOf<AppSettingsFeature>
    private let logger = Logger(label: "RealtimeEventEmitter")

    init(socketStore: SocketStore, settingsStore: StoreOf<AppSettingsFeature>) {
        self.socketStore = socketStore
        self.settingsStore = settingsStore
    }

    func sendMessageIgnored(id: UUID, connectionId: UUID) async {
        guard await shouldEmit() else { return }
        let event = ConversationItemIgnoredEvent(message_id: id)
        if let ws = await socketStore.socket(for: connectionId) {
            await ws.emitSilently(
                event,
                logger: logger,
                metadata: ["connectionId": .string(connectionId.uuidString)]
            )
        }
    }

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationItemAddedEvent(conversation_id: conversationId, message: dto)
        try await send(event: event, to: initiating)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationItemUpdatedEvent(conversation_id: conversationId, message: dto)
        try await send(event: event, to: initiating)
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async {
        guard await shouldEmit() else { return }
        let event = ConversationUpdatedEvent(conversation_id: dto.id, conversation: dto)
        await broadcast(event: event, excluding: excluding)
    }

    func broadcastToAllConnections(
        _ event: any RealtimeEvent,
        excluding: UUID?
    ) async {
        guard await shouldEmit() else { return }
        await broadcast(event: event, excluding: excluding)
    }

    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String: String]
    ) async {
        guard await shouldEmit() else { return }
        let event = ErrorEvent(error: RealtimeErrorPayload(message: msg, details: details))
        if let ws {
            try? await ws.emit(
                event,
                logger: logger,
                metadata: ["message": .string(msg)]
            )
            return
        }

        if let connectionId = connectionId, let socket = await socketStore.socket(for: connectionId) {
            do {
                try await socket.emit(
                    event,
                    logger: logger,
                    metadata: [
                        "connectionId": .string(connectionId.uuidString),
                        "message": .string(msg)
                    ]
                )
                return
            } catch {
                await socketStore.remove(id: connectionId)
                return
            }
        }

        await broadcast(event: event, excluding: nil)
    }

    // MARK: - Private helpers

    private func shouldEmit() async -> Bool {
        await MainActor.run {
            settingsStore.withState(\.isLocalRealtimeServerEnabled)
        }
    }

    private func send(event: any RealtimeEvent, to initiating: UUID?) async throws {
        if let initiating, let ws = await socketStore.socket(for: initiating) {
            try await ws.emit(
                event,
                logger: logger,
                metadata: ["connectionId": .string(initiating.uuidString)]
            )
        }
        await broadcast(event: event, excluding: initiating)
    }

    private func broadcast(event: any RealtimeEvent, excluding: UUID?) async {
        let sockets = await socketStore.allSockets()
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                try await socket.emit(
                    event,
                    logger: logger,
                    metadata: ["connectionId": .string(connectionId.uuidString)]
                )
            } catch {
                await socketStore.remove(id: connectionId)
            }
        }
    }
}
