//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case responseCreate = "response.create"
    case responseCancel = "response.cancel"
    case sessionUpdate = "session.update"
    case setupProviderProbeRequest = "setup.provider.probe.request"
    case modelsListRequest = "models.list.request"
    
    // outbound (server → client)
    case error = "error"
    
    case responseError = "response.error"
    case responseCreated = "response.created"
    case responseOutputText = "response.output_text"
    case responseCompleted = "response.completed"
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

struct ResponseCreateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCreate

    let message: ChatMessage
}

struct ResponseCancelEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCancel

    let response_id: String
}

struct SessionUpdateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.sessionUpdate

    let metadata: [String: String]?
}

// MARK: - Outbound Events (server → client)

struct ResponseCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCreated

    let response_id: String
}

struct ResponseErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseError

    let response_id: String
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

