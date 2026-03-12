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
        case .clientToolsUpdated: return try ClientToolsUpdatedEvent.fromJSON(payloadData)
        case .toolExecuteResult: return try ToolExecuteResultEvent.fromJSON(payloadData)
        case .conversationItemUpdateRequest: return try ConversationItemUpdateRequestEvent.fromJSON(payloadData)
        case .conversationResponseCreate: return try ConversationResponseCreateEvent.fromJSON(payloadData)
        case .conversationResponseCancel: return try ConversationResponseCancelRequestEvent.fromJSON(payloadData)
        case .conversationHistoryRequest: return try ConversationHistoryRequestEvent.fromJSON(payloadData)
        case .historySyncRequest: return try HistorySyncRequestEvent.fromJSON(payloadData)
        case .attachmentSyncPreflightRequest: return try AttachmentSyncPreflightRequestEvent.fromJSON(payloadData)
        case .conversationSubscribe: return try ConversationSubscribeEvent.fromJSON(payloadData)
        case .conversationListRequest: return try ConversationListRequestEvent.fromJSON(payloadData)
        case .conversationRenameRequest: return try ConversationRenameRequestEvent.fromJSON(payloadData)
        case .conversationTitleRegenerateRequest: return try ConversationTitleRegenerateRequestEvent.fromJSON(payloadData)
        case .conversationDeleteRequest: return try ConversationDeleteRequestEvent.fromJSON(payloadData)
        case .providerProbeRequest: return try ProviderProbeRequestEvent.fromJSON(payloadData)
        case .providerTagsRequest: return try ProviderTagsRequestEvent.fromJSON(payloadData)
        case .conversationTitleRegenerateFailed: return try ConversationTitleRegenerateFailedEvent.fromJSON(payloadData)
        case .conversationCreated: return try ConversationCreatedEvent.fromJSON(payloadData)
        case .conversationUpdated: return try ConversationUpdatedEvent.fromJSON(payloadData)
        case .conversationDeleted: return try ConversationDeletedEvent.fromJSON(payloadData)
        case .conversationListResponse: return try ConversationListResponseEvent.fromJSON(payloadData)
        case .conversationHistoryResponse: return try ConversationHistoryResponseEvent.fromJSON(payloadData)
        case .historySyncResponse: return try HistorySyncResponseEvent.fromJSON(payloadData)
        case .attachmentSyncPreflightResponse: return try AttachmentSyncPreflightResponseEvent.fromJSON(payloadData)
        case .conversationItemAdded: return try ConversationItemAddedEvent.fromJSON(payloadData)
        case .conversationItemIgnored: return try ConversationItemIgnoredEvent.fromJSON(payloadData)
        case .conversationItemUpdated: return try ConversationItemUpdatedEvent.fromJSON(payloadData)
        case .conversationResponseCreated: return try ConversationResponseCreatedEvent.fromJSON(payloadData)
        case .conversationResponseCompleted: return try ConversationResponseCompletedEvent.fromJSON(payloadData)
        case .conversationResponseFailed: return try ConversationResponseFailedEvent.fromJSON(payloadData)
        case .conversationResponseCancelled: return try ConversationResponseCancelledEvent.fromJSON(payloadData)
        case .providerProbeResponse: return try ProviderProbeResponseEvent.fromJSON(payloadData)
        case .providerTagsResponse: return try ProviderTagsResponseEvent.fromJSON(payloadData)
        case .providerModelLifecycle: return try ProviderModelLifecycleEvent.fromJSON(payloadData)
        case .realtimeReady: return try RealtimeReadyEvent.fromJSON(payloadData)
        case .toolExecuteRequest: return try ToolExecuteRequestEvent.fromJSON(payloadData)
        case .toolExecuteCancel: return try ToolExecuteCancelEvent.fromJSON(payloadData)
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
