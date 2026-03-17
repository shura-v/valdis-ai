//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case clientToolsUpdated = "client.tools.updated"
    case toolExecuteResult = "tool.execute.result"
    case toolExecuteError = "tool.execute.error"
    case conversationItemUpdateRequest = "conversation.item.update.request"
    case conversationHistoryRequest = "conversation.history.request"
    case historySyncRequest = "history.sync.request"
    case attachmentSyncPreflightRequest = "attachment.sync.preflight.request"
    case conversationSubscribe = "conversation.subscribe"
    case conversationListRequest = "conversation.list.request"
    case conversationRenameRequest = "conversation.rename.request"
    case conversationTitleRegenerateRequest = "conversation.title.regenerate"
    case conversationDeleteRequest = "conversation.delete.request"
    case providerProbeRequest = "provider.probe.request"
    case providerTagsRequest = "provider.tags.request"
    case conversationResponseCreate = "conversation.response.create"
    case conversationResponseCancel = "conversation.response.cancel"
    case conversationToolsSkip = "conversation.tools.skip"

    // outbound (server → client)
    case error = "error"
    case toolExecuteRequest = "tool.execute.request"
    case toolExecuteAbort = "tool.execute.abort"
    case conversationCreated = "conversation.created"
    case conversationUpdated = "conversation.updated"
    case conversationDeleted = "conversation.deleted"
    case conversationListResponse = "conversation.list.response"
    case conversationHistoryResponse = "conversation.history.response"
    case historySyncResponse = "history.sync.response"
    case attachmentSyncPreflightResponse = "attachment.sync.preflight.response"
    case conversationItemAdded = "conversation.item.added"
    case conversationItemIgnored = "conversation.item.ignored"
    case conversationItemUpdated = "conversation.item.updated"
    case conversationResponseCreated = "conversation.response.created"
    case conversationResponseCompleted = "conversation.response.completed"
    case conversationResponseFailed = "conversation.response.failed"
    case conversationResponseCancelled = "conversation.response.cancelled"
    case providerProbeResponse = "provider.probe.response"
    case providerTagsResponse = "provider.tags.response"
    case providerModelLifecycle = "provider.model.lifecycle"
    case realtimeReady = "realtime.ready"
}

struct RealtimeErrorPayload: Codable, Equatable, Sendable {
    let request_id: String?
    let message: String
    let details: [String: String]

    private enum CodingKeys: String, CodingKey {
        case request_id
        case message
        case details
        case error
    }

    init(request_id: String? = nil, message: String, details: [String: String] = [:]) {
        self.request_id = request_id
        self.message = message
        self.details = details
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.error) {
            let nested = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
            self.request_id = try nested.decodeIfPresent(String.self, forKey: .request_id)
            self.message = try nested.decode(String.self, forKey: .message)
            self.details = try nested.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        } else {
            self.request_id = try container.decodeIfPresent(String.self, forKey: .request_id)
            self.message = try container.decode(String.self, forKey: .message)
            self.details = try container.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var nested = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
        try nested.encodeIfPresent(request_id, forKey: .request_id)
        try nested.encode(message, forKey: .message)
        if details.isEmpty == false {
            try nested.encode(details, forKey: .details)
        }
    }

    func humanMessage() -> String {
        let base = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = base.isEmpty ? "Unexpected error" : base
        let sentence = head.hasSuffix(".") ? head : head + "."

        guard details.isEmpty == false else { return sentence }

        let kv = details.keys.sorted().map { key in
            let value = details[key]?.isEmpty == false ? details[key] : "-"
            return "\(key): \(value ?? "-")"
        }.joined(separator: ", ")

        return "\(sentence) (\(kv))"
    }
}

extension RealtimeErrorPayload {
    var displayMessage: String {
        SessionFailure.makeHeadline(from: message, fallback: "Unexpected error")
    }

    var appError: AppError? {
        AppError.from(realtimePayload: self)
    }
}

struct ErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.error
    let error: RealtimeErrorPayload
}

struct RealtimeReadyEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.realtimeReady
}

struct ToolExecutionPolicyDTO: Codable, Equatable, Sendable {
    let timeout_seconds: Double

    init(
        timeout_seconds: Double = 5
    ) {
        self.timeout_seconds = timeout_seconds
    }
}

protocol RealtimeEvent: Codable, Equatable, Sendable {
    static var eventType: RealtimeEventType { get }
    static func fromJSON(_ data: Data) throws -> Self
    func toJSON() throws -> Data
}

extension RealtimeEvent {
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = f.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return d
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(f.string(from: date))
        }
        return e
    }

    static func fromJSON(_ data: Data) throws -> Self {
        try decoder.decode(Self.self, from: data)
    }

    func toJSON() throws -> Data {
        try Self.encoder.encode(self)
    }
}
