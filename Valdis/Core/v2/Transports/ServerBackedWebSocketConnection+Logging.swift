//
//  ServerBackedWebSocketConnection+Logging.swift
//  Valdis
//
//  Created by Alexander Vlasov on 3. 12. 2025..
//

import Foundation
import Logging


internal extension ServerBackedWebSocketConnection {
    func logCommand(_ command: TransportCommand) {
        var commandMetadata: Logger.Metadata = [
            "commandId": .string(command.id.uuidString)
        ]

        switch command.payload {
        case let .realtime(envelope):
            commandMetadata.merge(metadata(for: envelope)) { _, new in new }
            logger.info("Sending websocket command", metadata: commandMetadata)
        case let .rest(rest):
            commandMetadata["restPath"] = .string(rest.path)
            commandMetadata["restMethod"] = .string(rest.method.rawValue.uppercased())
            commandMetadata["restCommandId"] = .string(rest.identifier.uuidString)
            logger.info("Sending REST command", metadata: commandMetadata)
        }
    }

    func metadata(for envelope: RealtimeEventEnvelope) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "eventKind": .string(envelope.type.rawValue)
        ]

        switch envelope.type {
        case .conversationItemsCreate:
            if let payload = envelope.decode(ConversationItemsCreateEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["itemsCount"] = .string(String(payload.items.count))
                metadata["requestId"] = .string(payload.request_id.uuidString)
            }

        case .conversationItemUpdateRequest:
            if let payload = envelope.decode(ConversationItemUpdateRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["messageId"] = .string(payload.message_id.uuidString)
                metadata["requestId"] = .string(payload.request_id.uuidString)
                if let response = payload.create_response {
                    metadata["responseId"] = .string(response.response_id.uuidString)
                }
            }

        case .conversationResponseCreate:
            if let payload = envelope.decode(ConversationResponseCreateEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["responseId"] = .string(payload.response_id.uuidString)
                if let replyTo = payload.reply_to {
                    metadata["replyTo"] = .string(replyTo.uuidString)
                }
                metadata["model"] = .string(payload.model)
                metadata["requestId"] = .string(payload.request_id.uuidString)
            }

        case .conversationResponseCancel:
            if let payload = envelope.decode(ConversationResponseCancelRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .conversationRenameRequest:
            if let payload = envelope.decode(ConversationRenameRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .conversationDeleteRequest:
            if let payload = envelope.decode(ConversationDeleteRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .providerTagsRequest:
            if let payload = envelope.decode(ProviderTagsRequestEvent.self) {
                metadata["requestId"] = .string(payload.request_id)
            }

        default:
            break
        }

        return metadata
    }

    func logOutbound(_ envelope: RealtimeEventEnvelope) {
        let payloadBytes = encodedEnvelopeSize(envelope) ?? envelope.payload.count
        var metadata = metadataForOutbound(envelope)
        metadata["payloadBytes"] = .stringConvertible(payloadBytes)
        metadata["eventKind"] = metadata["eventKind"] ?? .string(envelope.type.rawValue)

        if shouldRedactPayload(for: envelope.type) {
            logger.info(
                "WebSocket outbound [\(envelope.type.rawValue)] (payload redacted)",
                metadata: metadata
            )
            return
        }

        if let string = String(data: envelope.payload, encoding: .utf8) {
            logger.info(
                "WebSocket outbound [\(envelope.type.rawValue)]: \(string)",
                metadata: metadata
            )
        } else {
            metadata["payloadBase64"] = .string(envelope.payload.base64EncodedString())
            logger.info(
                "WebSocket outbound [\(envelope.type.rawValue)] (non-UTF8)",
                metadata: metadata
            )
        }
    }

    func logInbound(_ envelope: RealtimeEventEnvelope) {
        if shouldRedactPayload(for: envelope.type) {
            logger.info(
                "WebSocket inbound [\(envelope.type.rawValue)] \(redactedDescription(for: envelope))",
                metadata: metadataForInbound(envelope)
            )
            return
        }

        if let string = String(data: envelope.payload, encoding: .utf8) {
            logger.info("WebSocket inbound [\(envelope.type.rawValue)]: \(string)")
        } else {
            logger.info(
                "WebSocket inbound [\(envelope.type.rawValue)] (non-UTF8)",
                metadata: [
                    "payloadBase64": .string(envelope.payload.base64EncodedString()),
                    "length": .string(String(envelope.payload.count))
                ]
            )
        }

        logger.info("Received websocket event", metadata: metadataForInbound(envelope))
    }

    func shouldRedactPayload(for type: RealtimeEventType) -> Bool {
        switch type {
        case .conversationItemsCreate,
             .conversationItemUpdateRequest,
             .conversationResponseCreate:
            return true
        case .conversationListResponse,
             .conversationHistoryResponse,
             .historySyncRequest,
             .historySyncResponse:
            return true
        default:
            return false
        }
    }

    func redactedDescription(for envelope: RealtimeEventEnvelope) -> String {
        switch envelope.type {
        case .conversationListResponse:
            if let payload = envelope.decode(ConversationListResponseEvent.self) {
                return "(payload redacted, conversationCount=\(payload.conversations.count))"
            }
        case .conversationHistoryResponse:
            if let payload = envelope.decode(ConversationHistoryResponseEvent.self) {
                return "(payload redacted, messageCount=\(payload.messages.count))"
            }
        case .conversationItemsCreate:
            if let payload = envelope.decode(ConversationItemsCreateEvent.self) {
                return "(payload redacted, itemsCount=\(payload.items.count))"
            }
        case .conversationItemUpdateRequest:
            if let payload = envelope.decode(ConversationItemUpdateRequestEvent.self) {
                return "(payload redacted, conversationId=\(payload.conversation_id))"
            }
        case .conversationResponseCreate:
            if let payload = envelope.decode(ConversationResponseCreateEvent.self) {
                return "(payload redacted, responseId=\(payload.response_id))"
            }
        case .historySyncRequest:
            if let payload = envelope.decode(HistorySyncRequestEvent.self) {
                return "(payload redacted, outboundMessageCount=\(payload.messages.count))"
            }
        case .historySyncResponse:
            if let payload = envelope.decode(HistorySyncResponseEvent.self) {
                return "(payload redacted, messageCount=\(payload.messages.count))"
            }
        default:
            break
        }
        return "(payload redacted)"
    }

    func metadataForInbound(_ envelope: RealtimeEventEnvelope) -> Logger.Metadata {
        switch envelope.type {
        case .error:
            if let payload = envelope.decode(ErrorEvent.self) {
                return [
                    "eventKind": .string("error"),
                    "message": .string(payload.error.message)
                ]
            }

        case .conversationCreated:
            if let payload = envelope.decode(ConversationCreatedEvent.self) {
                return [
                    "eventKind": .string("conversation.created"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationUpdated:
            if let payload = envelope.decode(ConversationUpdatedEvent.self) {
                return [
                    "eventKind": .string("conversation.updated"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationDeleted:
            if let payload = envelope.decode(ConversationDeletedEvent.self) {
                return [
                    "eventKind": .string("conversation.deleted"),
                    "conversationId": .string(payload.conversation_id.uuidString)
                ]
            }

        case .conversationListResponse:
            if let payload = envelope.decode(ConversationListResponseEvent.self) {
                return [
                    "eventKind": .string("conversation.list.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationCount": .string(String(payload.conversations.count))
                ]
            }

        case .conversationHistoryResponse:
            if let payload = envelope.decode(ConversationHistoryResponseEvent.self) {
                return [
                    "eventKind": .string("conversation.history.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageCount": .string(String(payload.messages.count))
                ]
            }

        case .historySyncResponse:
            if let payload = envelope.decode(HistorySyncResponseEvent.self) {
                return [
                    "eventKind": .string("history.sync.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageCount": .string(String(payload.messages.count))
                ]
            }

        case .providerTagsResponse:
            if let payload = envelope.decode(ProviderTagsResponseEvent.self) {
                return [
                    "eventKind": .string("provider.tags.response"),
                    "requestId": .string(payload.request_id)
                ]
            }

        case .conversationItemAdded:
            if let payload = envelope.decode(ConversationItemAddedEvent.self) {
                return [
                    "eventKind": .string("conversation.item.added"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message.id.uuidString)
                ]
            }

        case .conversationItemUpdated:
            if let payload = envelope.decode(ConversationItemUpdatedEvent.self) {
                return [
                    "eventKind": .string("conversation.item.updated"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message.id.uuidString)
                ]
            }

        case .conversationItemIgnored:
            if let payload = envelope.decode(ConversationItemIgnoredEvent.self) {
                return [
                    "eventKind": .string("conversation.item.ignored"),
                    "messageId": .string(payload.message_id.uuidString)
                ]
            }

        case .conversationResponseCreated:
            if let payload = envelope.decode(ConversationResponseCreatedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.created"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString),
                    "model": .string(payload.model)
                ]
            }

        case .conversationResponseCompleted:
            if let payload = envelope.decode(ConversationResponseCompletedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.completed"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString)
                ]
            }

        case .conversationResponseFailed:
            if let payload = envelope.decode(ConversationResponseFailedEvent.self) {
                return [
                    "eventKind": .string("conversation.response.failed"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString),
                    "error": .string(payload.error.message)
                ]
            }

        case .conversationResponseCancelled:
            if let payload = envelope.decode(ConversationResponseCancelledEvent.self) {
                return [
                    "eventKind": .string("conversation.response.cancelled"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString)
                ]
            }

        default:
            break
        }

        return [
            "eventKind": .string(envelope.type.rawValue)
        ]
    }

    private func encodedEnvelopeSize(_ envelope: RealtimeEventEnvelope) -> Int? {
        do {
            let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
            let wrapped: [String: Any] = [
                "type": envelope.type.rawValue,
                "payload": payloadObject
            ]
            let encoded = try JSONSerialization.data(withJSONObject: wrapped)
            return encoded.count
        } catch {
            logger.error(
                "Failed to measure outbound payload size",
                metadata: [
                    "eventKind": .string(envelope.type.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }
}
