import Foundation
import Logging
import Vapor

protocol RealtimeEventEmitting: Sendable {
    func sendConversationMessageIgnored(id: UUID, connectionId: UUID) async
    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws
    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws
    func sendConversationStateChanged(
        _ dto: ConversationDTO,
        excluding: UUID?
    ) async
    func broadcastToAllConnections(
        _ event: RealtimeEvent,
        excluding: UUID?
    ) async
    func sendError(
        msg: String,
        ws: WebSocket?,
        connectionId: UUID?,
        details: [String: String]
    ) async
}

final class RealtimeEventEmitter: RealtimeEventEmitting {
    private let socketStore: SocketStore
    private let settings: AppSettings
    private let logger = Logger(label: "RealtimeEventEmitter")

    init(socketStore: SocketStore, settings: AppSettings) {
        self.socketStore = socketStore
        self.settings = settings
    }

    func sendConversationMessageIgnored(id: UUID, connectionId: UUID) async {
        guard await shouldEmit() else { return }
        guard let payload = try? RealtimeEventCodec.encodeString(
            ConversationMessageIgnoredEvent(message_id: id)
        ) else { return }
        if let ws = await socketStore.socket(for: connectionId) {
            logger.debug(
                "Sending \(RealtimeEventType.conversationMessageIgnored.rawValue) " +
                    "to connection \(connectionId.uuidString)"
            )
            do {
                try await ws.send(payload)
            } catch {
                logger.error(
                    "Failed to send \(RealtimeEventType.conversationMessageIgnored.rawValue) " +
                        "to connection \(connectionId.uuidString): \(String(describing: error))"
                )
            }
        } else {
            logger.debug(
                "No active socket for connection \(connectionId.uuidString) when sending ignored event"
            )
        }
    }

    func sendConversationMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationMessageCreatedEvent(conversation_id: conversationId, message: dto)
        try await send(event: event, to: initiating)
    }

    func sendConversationMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID,
        initiating: UUID?
    ) async throws {
        guard await shouldEmit() else { return }
        let event = ConversationMessageUpdatedEvent(conversation_id: conversationId, message: dto)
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
        _ event: RealtimeEvent,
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
        let errorPayload = RealtimeErrorPayload(message: msg, details: details)
        let event = ErrorEvent(error: errorPayload)
        let encoded = (try? RealtimeEventCodec.encodeString(event)) ?? ""
        logger.debug(
            "Sending \(RealtimeEventType.error.rawValue) with message \(msg) " +
                "details \(String(describing: details))"
        )
        if let ws {
            do {
                try await ws.send(encoded)
            } catch {
                logger.error("Failed to send error event to connection: \(String(describing: error))")
            }
            return
        }

        if let connectionId = connectionId, let socket = await socketStore.socket(for: connectionId) {
            do {
                logger.debug("Sending error event to connection \(connectionId.uuidString)")
                try await socket.send(encoded)
                return
            } catch {
                logger.error(
                    "Failed to send error event to connection \(connectionId.uuidString): \(String(describing: error))"
                )
            }
        }

        let sockets = await socketStore.allSockets()
        logger.debug("Broadcasting error event to \(sockets.count) connections")
        for (id, socket) in sockets {
            do {
                logger.debug("Sending error event to connection \(id.uuidString)")
                try await socket.send(encoded)
            } catch {
                logger.error(
                    "Failed to send error event to connection \(id.uuidString): \(String(describing: error))"
                )
                await socketStore.remove(id: id)
            }
        }
    }

    // MARK: - Private helpers

    private func shouldEmit() async -> Bool {
        await MainActor.run { settings.isUsingLocalRealtimeServer }
    }

    private func send(event: RealtimeEvent, to initiating: UUID?) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        if let initiating, let ws = await socketStore.socket(for: initiating) {
            logger.debug(
                "Sending \(type(of: event).eventType.rawValue) to connection \(initiating.uuidString)"
            )
            do {
                try await ws.send(payload)
            } catch {
                logger.error(
                    "Failed to send \(type(of: event).eventType.rawValue) to connection \(initiating.uuidString): " +
                        "\(String(describing: error))"
                )
                throw error
            }
        } else if initiating != nil {
            logger.debug("No active socket for initiating connection \(initiating!.uuidString)")
        }
        await broadcastPayload(payload, excluding: initiating)
    }

    private func broadcast(event: RealtimeEvent, excluding: UUID?) async {
        guard let payload = try? RealtimeEventCodec.encodeString(event) else { return }
        await broadcastPayload(payload, excluding: excluding)
    }

    private func broadcastPayload(_ payload: String, excluding: UUID?) async {
        let sockets = await socketStore.allSockets()
        logger.debug(
            "Broadcast payload to \(sockets.count) connections excluding \(excluding?.uuidString ?? "none")"
        )
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug("Sending broadcast payload to connection \(connectionId.uuidString)")
                try await socket.send(payload)
            } catch {
                logger.error(
                    "Failed to send broadcast payload to connection \(connectionId.uuidString): \(String(describing: error))"
                )
                await socketStore.remove(id: connectionId)
            }
        }
    }
}
