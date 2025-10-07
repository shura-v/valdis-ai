//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case messageSend = "message.send"
    case conversationHistoryRequest = "conversation.history.request"
    case sessionUpdate = "session.update"
    case responseCancel = "response.cancel"
    case setupProviderProbeRequest = "setup.provider.probe.request"
    case modelsListRequest = "models.list.request"

    // outbound (server → client)
    case error = "error"
    case conversationCreated = "conversation.created"
    case conversationHistoryResult = "conversation.history.result"
    case messageCreated = "message.created"
    case messageUpdated = "message.updated"
    case responseStarted = "response.started"
    case responseOutputText = "response.output_text"
    case responseCompleted = "response.completed"
    case responseError = "response.error"
    case setupProviderProbeResult = "setup.provider.probe.result"
    case modelsListResult = "models.list.result"
}

struct ErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.error
    let message: String
    let details: [String: String]
    
    func humanMessage() -> String {
        // Base sentence (ensure trailing ".")
        let base = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = base.isEmpty ? "Unexpected error" : base
        let sentence = head.hasSuffix(".") ? head : head + "."

        // No details — возвращаем только базовое сообщение
        guard details.isEmpty == false else { return sentence }

        // key: value для всех деталей, в стабильном порядке
        let kv = details.keys.sorted().map { key in
            let value = details[key]?.isEmpty == false ? details[key] : "-"
            return "\(key): \(value ?? "-")"
        }.joined(separator: ", ")

        return "\(sentence) (\(kv))"
    }
}

protocol RealtimeEvent: Codable {
    static var eventType: RealtimeEventType { get }
    static func fromJSON(_ data: Data) throws -> Self
    func toJSON() throws -> Data
}

extension RealtimeEvent {
    static func fromJSON(_ data: Data) throws -> Self {
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func toJSON() throws -> Data {
        return try JSONEncoder().encode(self)
    }
}

// MARK: - Inbound Events (client → server)

struct MessageSendEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageSend

    let conversation_id: UUID?
    let message_id: UUID
    let text: String
}

struct ConversationHistoryRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryRequest

    let request_id: String
    let conversation_id: UUID
}

struct SessionUpdateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.sessionUpdate

    let conversation_id: UUID?
    let after_message_id: UUID?
}

struct ResponseCancelEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCancel

    let response_id: String
}

// MARK: - Outbound Events (server → client)

struct ConversationCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationCreated

    let conversation_id: UUID
}

struct ConversationHistoryResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryResult

    let request_id: String
    let conversation_id: UUID
    let messages: [MessageDTO]
}

struct MessageCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageCreated

    let conversation_id: UUID
    let message: MessageDTO
}

struct MessageUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageUpdated

    let conversation_id: UUID
    let message: MessageDTO
}

struct ResponseStartedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseStarted

    let response_id: String
    let conversation_id: UUID
    let assistant_message_id: UUID
}

struct ResponseOutputTextEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseOutputText

    let response_id: String
    let text: String
}

struct ResponseCompletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCompleted

    let response_id: String
}

struct ResponseErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseError

    let response_id: String
}

struct SetupProviderProbeRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.setupProviderProbeRequest

    let request_id: String
    let provider_kind: String
    let baseURL: String
    let bearer: String
    let keychain_ref: String
    let connection_type: String
}

struct SetupProviderProbeResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.setupProviderProbeResult

    let request_id: String
    let provider_kind: String
    let ok: Bool
}

struct ModelsListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.modelsListRequest

    let request_id: String
}

struct ModelsListResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.modelsListResult
    
    let request_id: String
    let data: [ModelInfo]
}

struct ModelInfo: Codable {
    let id: String
}

