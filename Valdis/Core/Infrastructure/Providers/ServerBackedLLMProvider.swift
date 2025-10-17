//
//  ServerBackedLLMProvider.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-19.
//

import Foundation
import Logging

/// Describes additional capabilities exposed by providers that rely on the
/// realtime backend. This temporary protocol extends ``LLMProvider`` with
/// the methods that still operate on raw realtime events. As the refactor
/// progresses the high-level API will replace these low-level calls.
protocol ServerBackedLLMProviderType: LLMProvider {
    var connectionState: ServerBackedLLMProviderConnectionState { get }

    func sendConversationCreate(conversationId: UUID)
    func sendProviderResponse(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message],
        model: String,
        params: LLMParams?
    )
    func sendConversationSubscribe(conversationId: UUID?, after seq: Int?)
    func sendConversationHistoryRequest(
        requestId: UUID,
        conversationId: UUID,
        since seq: Int?
    )
}

enum ServerBackedLLMProviderConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
}

protocol EventEncoding: Sendable {
    func conversationCreate(conversationId: UUID) -> ConversationCreateEvent
    func providerResponseCreate(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message],
        model: String,
        params: LLMParams?
    ) -> ProviderResponseCreateEvent
    func conversationSubscribe(conversationId: UUID?, after seq: Int?) -> ConversationSubscribeEvent
    func conversationHistoryRequest(
        requestId: UUID,
        conversationId: UUID,
        since seq: Int?
    ) -> ConversationHistoryRequestEvent
}

struct DefaultEventEncoder: EventEncoding {
    func conversationCreate(conversationId: UUID) -> ConversationCreateEvent {
        ConversationCreateEvent(conversation_id: conversationId)
    }

    func providerResponseCreate(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message],
        model: String,
        params: LLMParams?
    ) -> ProviderResponseCreateEvent {
        ProviderResponseCreateEvent(
            conversation_id: conversationId,
            messages: messages,
            model: model,
            params: params
        )
    }

    func conversationSubscribe(conversationId: UUID?, after seq: Int?) -> ConversationSubscribeEvent {
        ConversationSubscribeEvent(conversation_id: conversationId, after_seq: seq)
    }

    func conversationHistoryRequest(
        requestId: UUID,
        conversationId: UUID,
        since seq: Int?
    ) -> ConversationHistoryRequestEvent {
        ConversationHistoryRequestEvent(
            request_id: requestId,
            conversation_id: conversationId,
            since_seq: seq
        )
    }
}

enum ServerBackedLLMProviderError: Error {
    case notImplemented
}

final class ServerBackedLLMProvider: ServerBackedLLMProviderType {
    private let agent: RealtimeAgent
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let eventEncoder: EventEncoding
    private let log = Logger(label: "ServerBackedLLMProvider")

    init(
        agent: RealtimeAgent,
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        eventEncoder: EventEncoding
    ) {
        self.agent = agent
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.eventEncoder = eventEncoder
    }

    var connectionState: ServerBackedLLMProviderConnectionState {
        switch agent.connectionState {
        case .disconnected:
            return .disconnected
        case .connecting:
            return .connecting
        case .connected:
            return .connected
        }
    }

    func sendConversationCreate(conversationId: UUID) {
        let event = eventEncoder.conversationCreate(conversationId: conversationId)
        log.debug("Sending conversation.create for \(conversationId)")
        agent.send(event: event)
    }

    func sendProviderResponse(
        conversationId: UUID,
        messages: [ProviderResponseCreateEvent.Message],
        model: String,
        params: LLMParams?
    ) {
        let event = eventEncoder.providerResponseCreate(
            conversationId: conversationId,
            messages: messages,
            model: model,
            params: params
        )
        log.debug("Sending provider.response.create for \(conversationId) with \(messages.count) message(s)")
        agent.send(event: event)
    }

    func sendConversationSubscribe(conversationId: UUID?, after seq: Int?) {
        let event = eventEncoder.conversationSubscribe(conversationId: conversationId, after: seq)
        log.debug("Sending conversation.subscribe for \(conversationId?.uuidString ?? "<nil>") after \(String(describing: seq))")
        agent.send(event: event)
    }

    func sendConversationHistoryRequest(
        requestId: UUID,
        conversationId: UUID,
        since seq: Int?
    ) {
        let event = eventEncoder.conversationHistoryRequest(
            requestId: requestId,
            conversationId: conversationId,
            since: seq
        )
        log.debug("Sending conversation.history.request requestId=\(requestId) conversation=\(conversationId) since=\(String(describing: seq))")
        agent.send(event: event)
    }

    // MARK: - LLMProvider

    func probeConnection() async throws {
        throw ServerBackedLLMProviderError.notImplemented
    }

    func listModels() async throws -> [String] {
        throw ServerBackedLLMProviderError.notImplemented
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: ServerBackedLLMProviderError.notImplemented)
        }
    }
}
