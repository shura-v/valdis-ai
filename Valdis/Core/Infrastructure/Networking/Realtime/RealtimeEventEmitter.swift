import ComposableArchitecture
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

final class RealtimeEventEmitter: RealtimeEventEmitting {
    private let socketStore: SocketStore
    private let settingsStore: StoreOf<AppSettingsFeature>
    private let logger = Logger(label: "RealtimeEventEmitter")

    init(socketStore: SocketStore, settingsStore: StoreOf<AppSettingsFeature>) {
        self.socketStore = socketStore
        self.settingsStore = settingsStore
    }

    func sendConversationMessageIgnored(id: UUID, connectionId: UUID) async {
        guard await shouldEmit() else { return }
        guard let payload = try? RealtimeEventCodec.encodeString(
            ConversationMessageIgnoredEvent(message_id: id)
        ) else { return }
        if let ws = await socketStore.socket(for: connectionId) {
            logger.debug(
                "Sending realtime event",
                metadata: [
                    "event": .string(RealtimeEventType.conversationMessageIgnored.rawValue),
                    "connectionId": .string(connectionId.uuidString)
                ]
            )
            do {
                try await ws.send(payload)
            } catch {
                logger.error(
                    "Failed to send realtime event",
                    metadata: [
                        "event": .string(RealtimeEventType.conversationMessageIgnored.rawValue),
                        "connectionId": .string(connectionId.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        } else {
            logger.debug(
                "No active socket for realtime event",
                metadata: [
                    "event": .string(RealtimeEventType.conversationMessageIgnored.rawValue),
                    "connectionId": .string(connectionId.uuidString)
                ]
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
        let errorPayload = RealtimeErrorPayload(message: msg, details: details)
        let event = ErrorEvent(error: errorPayload)
        let encoded = (try? RealtimeEventCodec.encodeString(event)) ?? ""
        logger.debug(
            "Sending realtime error",
            metadata: [
                "message": .string(msg),
                "details": .string(String(describing: details))
            ]
        )
        if let ws {
            do {
                try await ws.send(encoded)
            } catch {
                logger.error(
                    "Failed to send error event",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
            return
        }

        if let connectionId = connectionId, let socket = await socketStore.socket(for: connectionId) {
            do {
                logger.debug(
                    "Sending error event",
                    metadata: ["connectionId": .string(connectionId.uuidString)]
                )
                try await socket.send(encoded)
                return
            } catch {
                logger.error(
                    "Failed to send error event",
                    metadata: [
                        "connectionId": .string(connectionId.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }

        let sockets = await socketStore.allSockets()
        logger.debug(
            "Broadcasting error event",
            metadata: ["connectionCount": .stringConvertible(sockets.count)]
        )
        for (id, socket) in sockets {
            do {
                logger.debug(
                    "Sending error event",
                    metadata: ["connectionId": .string(id.uuidString)]
                )
                try await socket.send(encoded)
            } catch {
                logger.error(
                    "Failed to send error event",
                    metadata: [
                        "connectionId": .string(id.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
                await socketStore.remove(id: id)
            }
        }
    }

    // MARK: - Private helpers

    private func shouldEmit() async -> Bool {
        await MainActor.run {
            settingsStore.withState(\.isLocalRealtimeServerEnabled)
        }
    }

    private func send(event: any RealtimeEvent, to initiating: UUID?) async throws {
        let payload = try RealtimeEventCodec.encodeString(event)
        if let initiating, let ws = await socketStore.socket(for: initiating) {
            logger.debug(
                "Sending realtime event",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "connectionId": .string(initiating.uuidString)
                ]
            )
            do {
                try await ws.send(payload)
            } catch {
                logger.error(
                    "Failed to send realtime event",
                    metadata: [
                        "event": .string(type(of: event).eventType.rawValue),
                        "connectionId": .string(initiating.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
                throw error
            }
        } else if initiating != nil {
            logger.debug(
                "No active socket for realtime event",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "connectionId": .string(initiating!.uuidString)
                ]
            )
        }
        await broadcastPayload(payload, excluding: initiating)
    }

    private func broadcast(event: any RealtimeEvent, excluding: UUID?) async {
        guard let payload = try? RealtimeEventCodec.encodeString(event) else { return }
        await broadcastPayload(payload, excluding: excluding)
    }

    private func broadcastPayload(_ payload: String, excluding: UUID?) async {
        let sockets = await socketStore.allSockets()
        logger.debug(
            "Broadcasting realtime payload",
            metadata: [
                "connectionCount": .stringConvertible(sockets.count),
                "excluding": .string(excluding?.uuidString ?? "none")
            ]
        )
        for (connectionId, socket) in sockets {
            if let excluding, excluding == connectionId { continue }
            do {
                logger.debug(
                    "Sending realtime broadcast",
                    metadata: ["connectionId": .string(connectionId.uuidString)]
                )
                try await socket.send(payload)
            } catch {
                logger.error(
                    "Failed to send realtime broadcast",
                    metadata: [
                        "connectionId": .string(connectionId.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
                await socketStore.remove(id: connectionId)
            }
        }
    }
}
