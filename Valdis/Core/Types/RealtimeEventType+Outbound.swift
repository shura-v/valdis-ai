import Foundation

// MARK: - Outbound Events (server → client)

struct ToolExecuteRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteRequest

    let request_id: UUID
    let conversation_id: UUID
    let response_id: UUID
    let tool_call_id: UUID
    let tool_name: String
    let arguments: JSONValue
    let execution_policy: ToolExecutionPolicyDTO

    init(
        request_id: UUID,
        conversation_id: UUID,
        response_id: UUID,
        tool_call_id: UUID,
        tool_name: String,
        arguments: JSONValue,
        execution_policy: ToolExecutionPolicyDTO = .init()
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.response_id = response_id
        self.tool_call_id = tool_call_id
        self.tool_name = tool_name
        self.arguments = arguments
        self.execution_policy = execution_policy
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case response_id
        case tool_call_id
        case tool_name
        case arguments
        case execution_policy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.response_id = try container.decode(UUID.self, forKey: .response_id)
        self.tool_call_id = try container.decode(UUID.self, forKey: .tool_call_id)
        self.tool_name = try container.decode(String.self, forKey: .tool_name)
        self.arguments = try container.decode(JSONValue.self, forKey: .arguments)
        self.execution_policy = try container.decodeIfPresent(ToolExecutionPolicyDTO.self, forKey: .execution_policy) ?? .init()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(response_id, forKey: .response_id)
        try container.encode(tool_call_id, forKey: .tool_call_id)
        try container.encode(tool_name, forKey: .tool_name)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(execution_policy, forKey: .execution_policy)
    }
}

struct ToolExecuteCancelEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteCancel

    let request_id: UUID
    let conversation_id: UUID
    let response_id: UUID
    let tool_call_id: UUID
    let tool_name: String
}

struct ConversationToolsSkipEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationToolsSkip

    let conversation_id: UUID
    let response_id: UUID?
}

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
