import Foundation

// MARK: - Inbound Events (client → server)

struct ToolExecuteResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteResult

    enum ResultKind: String, Codable, Equatable, Sendable {
        case success
        case recoverable
        case failure
    }

    let request_id: UUID
    let conversation_id: UUID
    let response_id: UUID
    let tool_call_id: UUID
    let tool_name: String
    let result_kind: ResultKind
    let output: JSONValue?
    let error: RealtimeErrorPayload?

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case response_id
        case tool_call_id
        case tool_name
        case result_kind
        case output
        case error
    }

    init(
        request_id: UUID,
        conversation_id: UUID,
        response_id: UUID,
        tool_call_id: UUID,
        tool_name: String,
        result_kind: ResultKind,
        output: JSONValue?,
        error: RealtimeErrorPayload?
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.response_id = response_id
        self.tool_call_id = tool_call_id
        self.tool_name = tool_name
        self.result_kind = result_kind
        self.output = output
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        request_id = try container.decode(UUID.self, forKey: .request_id)
        conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        response_id = try container.decode(UUID.self, forKey: .response_id)
        tool_call_id = try container.decode(UUID.self, forKey: .tool_call_id)
        tool_name = try container.decode(String.self, forKey: .tool_name)
        output = try container.decodeIfPresent(JSONValue.self, forKey: .output)
        error = try container.decodeIfPresent(RealtimeErrorPayload.self, forKey: .error)
        result_kind = try container.decodeIfPresent(ResultKind.self, forKey: .result_kind)
            ?? Self.derivedResultKind(output: output, error: error)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(response_id, forKey: .response_id)
        try container.encode(tool_call_id, forKey: .tool_call_id)
        try container.encode(tool_name, forKey: .tool_name)
        try container.encode(result_kind, forKey: .result_kind)
        try container.encodeIfPresent(output, forKey: .output)
        try container.encodeIfPresent(error, forKey: .error)
    }

    private static func derivedResultKind(
        output: JSONValue?,
        error: RealtimeErrorPayload?
    ) -> ResultKind {
        switch (output, error) {
        case (.some, .some):
            return .recoverable
        case (.some, .none):
            return .success
        case (.none, .some), (.none, .none):
            return .failure
        }
    }
}

struct ConversationInputItem: Codable, Equatable, Sendable {
    let text: String
    let id: UUID
    let kind: MessageKind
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
}

struct ConversationResponseEnvelope: Codable, Equatable, Sendable {
    let response_id: UUID
    let reply_to: UUID?
    let model: String?
    let params: LLMParams?
    let prompt_mode: PromptMode?
    let language_code: String?
    let voice_gender_hint: TTSVoiceGender?
    let global_system_prompt: String?

    init(
        response_id: UUID,
        reply_to: UUID?,
        model: String?,
        params: LLMParams?,
        prompt_mode: PromptMode? = nil,
        language_code: String? = nil,
        voice_gender_hint: TTSVoiceGender? = nil,
        global_system_prompt: String? = nil
    ) {
        self.response_id = response_id
        self.reply_to = reply_to
        self.model = model
        self.params = params
        self.prompt_mode = prompt_mode
        self.language_code = language_code
        self.voice_gender_hint = voice_gender_hint
        self.global_system_prompt = global_system_prompt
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
    let create_response: ConversationResponseEnvelope?

    init(
        request_id: UUID,
        conversation_id: UUID,
        message_id: UUID,
        text: String,
        attachment_ids: [UUID]? = nil,
        create_response: ConversationResponseEnvelope?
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
            ConversationResponseEnvelope.self,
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
    let model: String?
    let params: LLMParams?
    let prompt_mode: PromptMode?
    let language_code: String?
    let voice_gender_hint: TTSVoiceGender?
    let global_system_prompt: String?

    init(
        request_id: UUID,
        conversation_id: UUID,
        reply_to: UUID?,
        response_id: UUID,
        model: String?,
        params: LLMParams?,
        prompt_mode: PromptMode? = nil,
        language_code: String? = nil,
        voice_gender_hint: TTSVoiceGender? = nil,
        global_system_prompt: String? = nil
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
        self.global_system_prompt = global_system_prompt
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
