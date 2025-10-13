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
        case .conversationCreate: return try ConversationCreateEvent.fromJSON(data)
        case .providerResponseCreate: return try ProviderResponseCreateEvent.fromJSON(data)
        case .conversationHistoryRequest: return try ConversationHistoryRequestEvent.fromJSON(data)
        case .conversationSubscribe: return try ConversationSubscribeEvent.fromJSON(data)
        case .conversationListRequest: return try ConversationListRequestEvent.fromJSON(data)
        case .conversationRenameRequest: return try ConversationRenameRequestEvent.fromJSON(data)
        case .conversationDeleteRequest: return try ConversationDeleteRequestEvent.fromJSON(data)
        case .providerProbeRequest: return try ProviderProbeRequestEvent.fromJSON(data)
        case .providerModelListRequest: return try ProviderModelListRequestEvent.fromJSON(data)
        case .providerResponseCreated: return try ProviderResponseCreatedEvent.fromJSON(data)
        case .conversationCreated: return try ConversationCreatedEvent.fromJSON(data)
        case .conversationUpdated: return try ConversationUpdatedEvent.fromJSON(data)
        case .conversationDeleted: return try ConversationDeletedEvent.fromJSON(data)
        case .conversationListResponse: return try ConversationListResponseEvent.fromJSON(data)
        case .conversationHistoryResponse: return try ConversationHistoryResponseEvent.fromJSON(data)
        case .conversationMessageCreated: return try ConversationMessageCreatedEvent.fromJSON(data)
        case .conversationMessageIgnored: return try ConversationMessageIgnoredEvent.fromJSON(data)
        case .conversationMessageUpdated: return try ConversationMessageUpdatedEvent.fromJSON(data)
        case .providerProbeResponse: return try ProviderProbeResponseEvent.fromJSON(data)
        case .providerModelListResponse: return try ProviderModelListResponseEvent.fromJSON(data)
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
