//
//  RealtimeEventCodec.swift
//  Valdis
//
//  Thin, strongly-typed codec for WS events.
//  NOTE: This file defines the CODEC LAYER for realtime events.
//  Compatible with Vapor 4.117 WebSocket handlers.
//

import Foundation

enum RealtimeEventCodec {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func decode(_ data: Data) throws -> RealtimeEvent {
        let envelope = try decoder.decode(EventEnvelope.self, from: data)
        switch envelope.type {
        case .error: return try ErrorEvent.fromJSON(data)
        case .messageSend: return try MessageSendEvent.fromJSON(data)
        case .conversationHistoryRequest: return try ConversationHistoryRequestEvent.fromJSON(data)
        case .responseCancel: return try ResponseCancelEvent.fromJSON(data)
        case .sessionUpdate: return try SessionUpdateEvent.fromJSON(data)
        case .conversationsListRequest: return try ConversationsListRequestEvent.fromJSON(data)
        case .conversationRenameRequest: return try ConversationRenameRequestEvent.fromJSON(data)
        case .conversationDeleteRequest: return try ConversationDeleteRequestEvent.fromJSON(data)
        case .setupProviderProbeRequest: return try SetupProviderProbeRequestEvent.fromJSON(data)
        case .modelsListRequest: return try ModelsListRequestEvent.fromJSON(data)
        case .responseError: return try ResponseErrorEvent.fromJSON(data)
        case .conversationCreated: return try ConversationCreatedEvent.fromJSON(data)
        case .conversationUpdated: return try ConversationUpdatedEvent.fromJSON(data)
        case .conversationDeleted: return try ConversationDeletedEvent.fromJSON(data)
        case .conversationsListResult: return try ConversationsListResultEvent.fromJSON(data)
        case .conversationHistoryResult: return try ConversationHistoryResultEvent.fromJSON(data)
        case .messageCreated: return try MessageCreatedEvent.fromJSON(data)
        case .messageUpdated: return try MessageUpdatedEvent.fromJSON(data)
        case .responseOutputText: return try ResponseOutputTextEvent.fromJSON(data)
        case .responseCompleted: return try ResponseCompletedEvent.fromJSON(data)
        case .responseCancelled: return try ResponseCancelledEvent.fromJSON(data)
        case .responseStarted: return try ResponseStartedEvent.fromJSON(data)
        case .setupProviderProbeResult: return try SetupProviderProbeResultEvent.fromJSON(data)
        case .modelsListResult: return try ModelsListResultEvent.fromJSON(data)
        }
    }

    static func encode(_ event: RealtimeEvent) throws -> Data {
        // 1) кодируем само событие
        let payload = try event.toJSON()
        // 2) превращаем в словарь и добавляем type
        guard var obj = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw NSError(
                domain: "RealtimeEventCodec",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Invalid payload"]
            )
        }
        obj["type"] = type(of: event).eventType.rawValue
        // 3) обратно в Data
        return try JSONSerialization.data(withJSONObject: obj, options: [])
    }

    static func encodeString(_ event: RealtimeEvent) throws -> String {
        let data = try encode(event)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

private struct EventEnvelope: Decodable {
    let type: RealtimeEventType
}
