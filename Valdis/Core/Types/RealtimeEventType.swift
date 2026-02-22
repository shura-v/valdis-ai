//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case conversationItemsCreate = "conversation.items.create"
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

    // outbound (server → client)
    case error = "error"
    case conversationTitleRegenerateFailed = "conversation.title.regenerate.failed"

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
    let message: String
    let details: [String: String]

    private enum CodingKeys: String, CodingKey {
        case message
        case details
        case error
    }

    init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.error) {
            let nested = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
            self.message = try nested.decode(String.self, forKey: .message)
            self.details = try nested.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        } else {
            self.message = try container.decode(String.self, forKey: .message)
            self.details = try container.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var nested = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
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
        guard let stableCode = details["app_error_code"],
              let code = AppErrorCode(stableCode: stableCode) else {
            return nil
        }

        let context = details["app_error_context"].flatMap(AppErrorContext.init(rawValue:))
        return AppError(
            code: code,
            context: context,
            details: AppErrorDetails(details),
            underlying: nil
        )
    }
}

struct ErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.error
    let error: RealtimeErrorPayload
}

struct RealtimeReadyEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.realtimeReady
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

// MARK: - Inbound Events (client → server)

struct ConversationItemsCreateEvent: RealtimeEvent {
    struct Item: Codable, Equatable, Sendable {
        let text: String
        let id: UUID
        let attachmentIDs: [UUID]

        init(
            text: String,
            id: UUID,
            kind: MessageKind = .chat,
            attachmentIDs: [UUID] = []
        ) {
            self.text = text
            self.id = id
            self.kind = kind
            self.attachmentIDs = attachmentIDs
        }

        private enum CodingKeys: String, CodingKey {
            case text
            case id
            case kind
            case attachmentIDs = "attachment_ids"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.text = try container.decode(String.self, forKey: .text)
            self.id = try container.decode(UUID.self, forKey: .id)
            self.kind = try container.decodeIfPresent(MessageKind.self, forKey: .kind) ?? .chat
            self.attachmentIDs = try container.decodeIfPresent([UUID].self, forKey: .attachmentIDs) ?? []
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(text, forKey: .text)
            try container.encode(id, forKey: .id)
            try container.encode(kind, forKey: .kind)
            try container.encode(attachmentIDs, forKey: .attachmentIDs)
        }

        let kind: MessageKind
    }

    struct ResponseEnvelope: Codable, Equatable, Sendable {
        let response_id: UUID
        let reply_to: UUID?
        let model: String
        let params: LLMParams?
        let prompt_mode: PromptMode?
        let language_code: String?
        let voice_gender_hint: TTSVoiceGender?

        init(
            response_id: UUID,
            reply_to: UUID?,
            model: String,
            params: LLMParams?,
            prompt_mode: PromptMode? = nil,
            language_code: String? = nil,
            voice_gender_hint: TTSVoiceGender? = nil
        ) {
            self.response_id = response_id
            self.reply_to = reply_to
            self.model = model
            self.params = params
            self.prompt_mode = prompt_mode
            self.language_code = language_code
            self.voice_gender_hint = voice_gender_hint
        }
    }

    static let eventType = RealtimeEventType.conversationItemsCreate

    let request_id: UUID
    let conversation_id: UUID
    let items: [Item]
    let create_response: ResponseEnvelope?
    let has_more: Bool

    init(
        request_id: UUID,
        conversation_id: UUID,
        items: [Item],
        create_response: ResponseEnvelope? = nil,
        has_more: Bool = false
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.items = items
        self.create_response = create_response
        self.has_more = has_more
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case items
        case create_response
        case has_more
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.items = try container.decode([Item].self, forKey: .items)
        self.create_response = try container.decodeIfPresent(ResponseEnvelope.self, forKey: .create_response)
        self.has_more = try container.decodeIfPresent(Bool.self, forKey: .has_more) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(create_response, forKey: .create_response)
        if has_more {
            try container.encode(has_more, forKey: .has_more)
        }
    }
}

struct ConversationItemUpdateRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationItemUpdateRequest

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case message_id
        case text
        case attachment_ids
        case create_response
    }

    let request_id: UUID
    let conversation_id: UUID
    let message_id: UUID
    let text: String
    let attachment_ids: [UUID]?
    let create_response: ConversationItemsCreateEvent.ResponseEnvelope?

    init(
        request_id: UUID,
        conversation_id: UUID,
        message_id: UUID,
        text: String,
        attachment_ids: [UUID]? = nil,
        create_response: ConversationItemsCreateEvent.ResponseEnvelope?
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.message_id = message_id
        self.text = text
        self.attachment_ids = attachment_ids
        self.create_response = create_response
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.message_id = try container.decode(UUID.self, forKey: .message_id)
        self.text = try container.decode(String.self, forKey: .text)
        self.attachment_ids = try container.decodeIfPresent([UUID].self, forKey: .attachment_ids)
        self.create_response = try container.decodeIfPresent(
            ConversationItemsCreateEvent.ResponseEnvelope.self,
            forKey: .create_response
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(message_id, forKey: .message_id)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(attachment_ids, forKey: .attachment_ids)
        try container.encodeIfPresent(create_response, forKey: .create_response)
    }
}

struct ConversationResponseCreateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCreate

    let request_id: UUID
    let conversation_id: UUID
    let reply_to: UUID?
    let response_id: UUID
    let model: String
    let params: LLMParams?
    let prompt_mode: PromptMode?
    let language_code: String?
    let voice_gender_hint: TTSVoiceGender?

    init(
        request_id: UUID,
        conversation_id: UUID,
        reply_to: UUID?,
        response_id: UUID,
        model: String,
        params: LLMParams?,
        prompt_mode: PromptMode? = nil,
        language_code: String? = nil,
        voice_gender_hint: TTSVoiceGender? = nil
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.reply_to = reply_to
        self.response_id = response_id
        self.model = model
        self.params = params
        self.prompt_mode = prompt_mode
        self.language_code = language_code
        self.voice_gender_hint = voice_gender_hint
    }
}

struct ConversationResponseCancelRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCancel

    let conversation_id: UUID

    init(conversation_id: UUID) {
        self.conversation_id = conversation_id
    }
}

struct ConversationSubscribeEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationSubscribe

    let conversation_id: UUID?
    let after_seq: Int?
}

struct ConversationListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListRequest

    let request_id: UUID
    let payload_limit_bytes: Int

    init(request_id: UUID, payload_limit_bytes: Int = 0) {
        self.request_id = request_id
        self.payload_limit_bytes = payload_limit_bytes
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case payload_limit_bytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.payload_limit_bytes = try container.decodeIfPresent(Int.self, forKey: .payload_limit_bytes) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        if payload_limit_bytes > 0 {
            try container.encode(payload_limit_bytes, forKey: .payload_limit_bytes)
        }
    }
}

struct ConversationRenameRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationRenameRequest

    let conversation_id: UUID
    let title: String?
}

struct ConversationTitleRegenerateRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationTitleRegenerateRequest

    let conversation_id: UUID
    let force: Bool
}

struct ConversationTitleRegenerateFailedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationTitleRegenerateFailed

    let conversation_id: UUID
    let code: String
    let message: String
}

struct ConversationDeleteRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleteRequest

    let conversation_id: UUID
}

struct HistorySyncRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.historySyncRequest

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let messages: [MessageSnapshot]
    let conversation: ConversationSnapshot?
    let payload_limit_bytes: Int

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        conversation: ConversationSnapshot?,
        payload_limit_bytes: Int = 0
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.messages = messages
        self.conversation = conversation
        self.payload_limit_bytes = payload_limit_bytes
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case cursor
        case messages
        case conversation
        case payload_limit_bytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.cursor = try container.decode(HistorySyncCursor.self, forKey: .cursor)
        self.messages = try container.decode([MessageSnapshot].self, forKey: .messages)
        self.conversation = try container.decodeIfPresent(ConversationSnapshot.self, forKey: .conversation)
        self.payload_limit_bytes = try container.decodeIfPresent(Int.self, forKey: .payload_limit_bytes) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(messages, forKey: .messages)
        try container.encodeIfPresent(conversation, forKey: .conversation)
        if payload_limit_bytes > 0 {
            try container.encode(payload_limit_bytes, forKey: .payload_limit_bytes)
        }
    }
}

struct AttachmentSyncPreflightRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.attachmentSyncPreflightRequest

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let candidate_attachment_ids: [UUID]

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        candidate_attachment_ids: [UUID]
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.candidate_attachment_ids = candidate_attachment_ids
    }
}

struct ConversationHistoryRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryRequest

    let request_id: UUID
    let conversation_id: UUID
    let since_seq: Int?
}

// MARK: - Outbound Events (server → client)

struct ConversationCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationCreated

    let conversation_id: UUID
    let conversation: ConversationDTO?
}

struct ConversationUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationUpdated

    let conversation_id: UUID
    let conversation: ConversationDTO
}

struct ConversationDeletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleted

    let conversation_id: UUID
}

struct ConversationListResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListResponse

    let request_id: UUID
    let conversations: [ConversationDTO]
    let has_more: Bool

    init(
        request_id: UUID,
        conversations: [ConversationDTO],
        has_more: Bool = false
    ) {
        self.request_id = request_id
        self.conversations = conversations
        self.has_more = has_more
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversations
        case has_more
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversations = try container.decode([ConversationDTO].self, forKey: .conversations)
        self.has_more = try container.decodeIfPresent(Bool.self, forKey: .has_more) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversations, forKey: .conversations)
        if has_more {
            try container.encode(has_more, forKey: .has_more)
        }
    }
}

struct ConversationHistoryResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryResponse

    let request_id: UUID
    let conversation_id: UUID
    let messages: [MessageDTO]
}

struct HistorySyncResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.historySyncResponse

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let messages: [MessageSnapshot]
    let has_more: Bool

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        has_more: Bool = false
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.messages = messages
        self.has_more = has_more
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case cursor
        case messages
        case has_more
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.cursor = try container.decode(HistorySyncCursor.self, forKey: .cursor)
        self.messages = try container.decode([MessageSnapshot].self, forKey: .messages)
        self.has_more = try container.decodeIfPresent(Bool.self, forKey: .has_more) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(messages, forKey: .messages)
        if has_more {
            try container.encode(has_more, forKey: .has_more)
        }
    }
}

struct AttachmentSyncPreflightResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.attachmentSyncPreflightResponse

    let request_id: UUID
    let conversation_id: UUID
    let upload_attachment_ids: [UUID]
    let download_attachment_ids: [UUID]
}

struct ConversationItemAddedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationItemAdded

    let conversation_id: UUID
    let message: MessageDTO
}

struct ConversationItemIgnoredEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationItemIgnored

    let message_id: UUID
}

struct ConversationItemUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationItemUpdated

    let conversation_id: UUID
    let message: MessageDTO
}

struct ConversationResponseCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCreated

    let conversation_id: UUID
    let response_id: UUID
    let created_at: Date
    let model: String
}

struct ConversationResponseCompletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCompleted

    let conversation_id: UUID
    let response_id: UUID
    let updated_at: Date
}

struct ConversationResponseFailedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseFailed

    let conversation_id: UUID
    let response_id: UUID
    let error: RealtimeErrorPayload
    let updated_at: Date
}

struct ConversationResponseCancelledEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCancelled

    let conversation_id: UUID
    let response_id: UUID
    let updated_at: Date
}

struct ProviderProbeRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeRequest

    let request_id: String
    let capability: String
}

struct ProviderProbeResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeResponse

    let request_id: String
    let capability: String
    let ok: Bool
}

struct ProviderTagsRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerTagsRequest

    let request_id: String
}

struct ProviderTagsResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerTagsResponse

    let request_id: String
    let data: [TagInfo]
    let error: String?
}

struct ProviderModelLifecycleEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerModelLifecycle

    let capability: Capability
    let provider_id: UUID
    let provider_kind: ProviderKind
    let model_id: String
    let action: ProviderModelLifecycleAction
    let status: ProviderModelLifecycleStatus
    let message: String?
}

enum ProviderModelLifecycleAction: String, Codable, Equatable, Sendable {
    case unload

    init?(_ source: ModelLifecycleAction) {
        switch source {
        case .unload:
            self = .unload
        }
    }
}

enum ProviderModelLifecycleStatus: String, Codable, Equatable, Sendable {
    case started
    case succeeded
    case failed

    init?(_ source: ModelLifecycleStatus) {
        switch source {
        case .started:
            self = .started
        case .succeeded:
            self = .succeeded
        case .failed:
            self = .failed
        }
    }
}

struct TagInfo: Codable, Equatable {
    let id: String
}

struct MessageDTO: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case conversation_id
        case seq
        case is_deleted
        case role
        case kind
        case text
        case attachment_ids
        case created_at
        case updated_at
    }

    let id: UUID
    let conversation_id: UUID
    let seq: Int
    let is_deleted: Bool
    let role: MessageRole
    let kind: MessageKind
    let text: String
    let attachment_ids: [UUID]
    let created_at: Date
    let updated_at: Date

    init(
        id: UUID,
        conversation_id: UUID,
        seq: Int,
        is_deleted: Bool = false,
        role: MessageRole,
        kind: MessageKind = .chat,
        text: String,
        attachment_ids: [UUID] = [],
        created_at: Date,
        updated_at: Date
    ) {
        self.id = id
        self.conversation_id = conversation_id
        self.seq = seq
        self.is_deleted = is_deleted
        self.role = role
        self.kind = kind
        self.text = text
        self.attachment_ids = attachment_ids
        self.created_at = created_at
        self.updated_at = updated_at
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.seq = try container.decode(Int.self, forKey: .seq)
        self.is_deleted = try container.decodeIfPresent(Bool.self, forKey: .is_deleted) ?? false
        self.role = try container.decode(MessageRole.self, forKey: .role)
        self.kind = try container.decodeIfPresent(MessageKind.self, forKey: .kind) ?? .chat
        self.text = try container.decode(String.self, forKey: .text)
        self.attachment_ids = try container.decodeIfPresent([UUID].self, forKey: .attachment_ids) ?? []
        self.created_at = try container.decode(Date.self, forKey: .created_at)
        self.updated_at = try container.decode(Date.self, forKey: .updated_at)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(seq, forKey: .seq)
        try container.encode(is_deleted, forKey: .is_deleted)
        try container.encode(role, forKey: .role)
        try container.encode(kind, forKey: .kind)
        try container.encode(text, forKey: .text)
        try container.encode(attachment_ids, forKey: .attachment_ids)
        try container.encode(created_at, forKey: .created_at)
        try container.encode(updated_at, forKey: .updated_at)
    }

    init(snapshot: MessageSnapshot) {
        self.init(
            id: snapshot.id,
            conversation_id: snapshot.conversationId,
            seq: snapshot.seq,
            is_deleted: snapshot.isDeleted,
            role: snapshot.role,
            kind: snapshot.kind,
            text: snapshot.text,
            attachment_ids: snapshot.attachmentIDs,
            created_at: snapshot.createdAt,
            updated_at: snapshot.updatedAt
        )
    }

    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: id,
            conversationId: conversation_id,
            seq: seq,
            isDeleted: is_deleted,
            role: role,
            kind: kind,
            text: text,
            createdAt: created_at,
            updatedAt: updated_at,
            attachmentIDs: attachment_ids
        )
    }
}

struct ConversationDTO: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case created_at
        case last_activity_at
        case last_error_message
        case state
        case is_deleted
    }

    let id: UUID
    let title: String?
    let created_at: Date
    let last_activity_at: Date
    let last_error_message: String
    let state: ConversationState
    let is_deleted: Bool

    init(
        id: UUID,
        title: String?,
        created_at: Date,
        last_activity_at: Date,
        last_error_message: String = "",
        state: ConversationState,
        is_deleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.created_at = created_at
        self.last_activity_at = last_activity_at
        self.last_error_message = last_error_message
        self.state = state
        self.is_deleted = is_deleted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.created_at = try container.decode(Date.self, forKey: .created_at)
        self.last_activity_at = try container.decode(Date.self, forKey: .last_activity_at)
        self.last_error_message = try container.decodeIfPresent(String.self, forKey: .last_error_message) ?? ""
        self.state = try container.decode(ConversationState.self, forKey: .state)
        self.is_deleted = try container.decodeIfPresent(Bool.self, forKey: .is_deleted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(created_at, forKey: .created_at)
        try container.encode(last_activity_at, forKey: .last_activity_at)
        try container.encode(last_error_message, forKey: .last_error_message)
        try container.encode(state, forKey: .state)
        try container.encode(is_deleted, forKey: .is_deleted)
    }

    init(snapshot: ConversationSnapshot) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            created_at: snapshot.createdAt,
            last_activity_at: snapshot.lastActivityAt,
            last_error_message: snapshot.lastErrorMessage,
            state: snapshot.state,
            is_deleted: snapshot.isDeleted
        )
    }
}
