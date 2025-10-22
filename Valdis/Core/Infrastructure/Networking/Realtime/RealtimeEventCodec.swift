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

    static func decode(_ data: Data) throws -> any RealtimeEvent {
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let typeRaw = object["type"] as? String,
            let type = RealtimeEventType(rawValue: typeRaw),
            let payloadObject = object["payload"]
        else {
            throw NSError(
                domain: "RealtimeEventCodec",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid envelope"]
            )
        }

        let payloadData = try JSONSerialization.data(withJSONObject: payloadObject)

        switch type {
        case .error: return try ErrorEvent.fromJSON(payloadData)
        case .conversationCreate: return try ConversationCreateEvent.fromJSON(payloadData)
        case .providerResponseCreate: return try ProviderResponseCreateEvent.fromJSON(payloadData)
        case .conversationHistoryRequest: return try ConversationHistoryRequestEvent.fromJSON(payloadData)
        case .conversationSubscribe: return try ConversationSubscribeEvent.fromJSON(payloadData)
        case .conversationListRequest: return try ConversationListRequestEvent.fromJSON(payloadData)
        case .conversationRenameRequest: return try ConversationRenameRequestEvent.fromJSON(payloadData)
        case .conversationDeleteRequest: return try ConversationDeleteRequestEvent.fromJSON(payloadData)
        case .providerProbeRequest: return try ProviderProbeRequestEvent.fromJSON(payloadData)
        case .providerModelListRequest: return try ProviderModelListRequestEvent.fromJSON(payloadData)
        case .conversationCreated: return try ConversationCreatedEvent.fromJSON(payloadData)
        case .conversationUpdated: return try ConversationUpdatedEvent.fromJSON(payloadData)
        case .conversationDeleted: return try ConversationDeletedEvent.fromJSON(payloadData)
        case .conversationListResponse: return try ConversationListResponseEvent.fromJSON(payloadData)
        case .conversationHistoryResponse: return try ConversationHistoryResponseEvent.fromJSON(payloadData)
        case .conversationMessageCreated: return try ConversationMessageCreatedEvent.fromJSON(payloadData)
        case .conversationMessageIgnored: return try ConversationMessageIgnoredEvent.fromJSON(payloadData)
        case .conversationMessageUpdated: return try ConversationMessageUpdatedEvent.fromJSON(payloadData)
        case .providerProbeResponse: return try ProviderProbeResponseEvent.fromJSON(payloadData)
        case .providerModelListResponse: return try ProviderModelListResponseEvent.fromJSON(payloadData)
        }
    }

    static func encode(_ event: any RealtimeEvent) throws -> Data {
        let payload = try event.toJSON()
        guard let payloadObject = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw NSError(
                domain: "RealtimeEventCodec",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Invalid payload"]
            )
        }
        let envelope: [String: Any] = [
            "type": type(of: event).eventType.rawValue,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: envelope, options: [])
    }

    static func encodeString(_ event: any RealtimeEvent) throws -> String {
        let data = try encode(event)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
