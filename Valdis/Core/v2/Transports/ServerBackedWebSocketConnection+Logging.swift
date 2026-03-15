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
                metadata["model"] = .string(payload.model ?? "nil")
                metadata["requestId"] = .string(payload.request_id.uuidString)
            }

        case .conversationResponseCancel:
            if let payload = envelope.decode(ConversationResponseCancelRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
            }

        case .conversationToolsSkip:
            if let payload = envelope.decode(ConversationToolsSkipEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                if let responseID = payload.response_id {
                    metadata["responseId"] = .string(responseID.uuidString)
                }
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

        case .attachmentSyncPreflightRequest:
            if let payload = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
                metadata["conversationId"] = .string(payload.conversation_id.uuidString)
                metadata["requestId"] = .string(payload.request_id.uuidString)
                metadata["candidateAttachmentCount"] = .stringConvertible(payload.candidate_attachment_ids.count)
            }

        case .clientToolsUpdated:
            if let payload = envelope.decode(ClientToolsUpdatedEvent.self) {
                metadata["toolsEnabled"] = .stringConvertible(payload.tools_enabled)
                metadata["toolCount"] = .stringConvertible(payload.tools.count)
                metadata["enabledToolCount"] = .stringConvertible(payload.tools.filter(\.enabled).count)
                metadata["useServerTools"] = .stringConvertible(payload.use_server_tools)
            }

        default:
            break
        }

        return metadata
    }

    func logOutbound(_ envelope: RealtimeEventEnvelope) {
        var metadata = metadata(for: envelope)
        metadata.merge(metadataForOutbound(envelope)) { current, _ in current }
        logRealtimeEnvelope(envelope, direction: "outbound", baseMetadata: metadata)
    }

    func logInbound(_ envelope: RealtimeEventEnvelope) {
        var metadata = metadata(for: envelope)
        metadata.merge(metadataForInbound(envelope)) { current, _ in current }
        logRealtimeEnvelope(envelope, direction: "inbound", baseMetadata: metadata)
        logger.info("Received websocket event", metadata: metadataForInbound(envelope))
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

        case .attachmentSyncPreflightResponse:
            if let payload = envelope.decode(AttachmentSyncPreflightResponseEvent.self) {
                return [
                    "eventKind": .string("attachment.sync.preflight.response"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "uploadCount": .stringConvertible(payload.upload_attachment_ids.count),
                    "downloadCount": .stringConvertible(payload.download_attachment_ids.count)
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
                    "messageId": .string(payload.message.id.uuidString),
                    "role": .string(payload.message.role.rawValue)
                ]
            }

        case .conversationItemUpdated:
            if let payload = envelope.decode(ConversationItemUpdatedEvent.self) {
                return [
                    "eventKind": .string("conversation.item.updated"),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "messageId": .string(payload.message.id.uuidString),
                    "role": .string(payload.message.role.rawValue)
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

        case .toolExecuteAbort:
            if let payload = envelope.decode(ToolExecuteAbortEvent.self) {
                return [
                    "eventKind": .string("tool.execute.abort"),
                    "requestId": .string(payload.request_id.uuidString),
                    "conversationId": .string(payload.conversation_id.uuidString),
                    "responseId": .string(payload.response_id.uuidString),
                    "toolCallId": .string(payload.tool_call_id.uuidString),
                    "toolName": .string(payload.tool_name)
                ]
            }

        default:
            break
        }

        return [
            "eventKind": .string(envelope.type.rawValue)
        ]
    }

    private func logRealtimeEnvelope(
        _ envelope: RealtimeEventEnvelope,
        direction: String,
        baseMetadata: Logger.Metadata
    ) {
        var metadata: Logger.Metadata = ["direction": .string(direction)]
        metadata.merge(baseMetadata) { current, _ in current }
        metadata["eventKind"] = metadata["eventKind"] ?? .string(envelope.type.rawValue)

        let summary = LogRedactor.summarize(envelope.payload)
        metadata.merge(summary.metadata) { _, new in new }

        logger.info("WebSocket \(direction)", metadata: metadata)
    }
}
