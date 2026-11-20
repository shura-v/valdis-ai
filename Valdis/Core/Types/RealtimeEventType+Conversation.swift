import Foundation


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

    let request_id: UUID
    let conversation_id: UUID

    init(request_id: UUID, conversation_id: UUID) {
        self.request_id = request_id
        self.conversation_id = conversation_id
    }
}

struct ConversationSubscribeEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationSubscribe

    let request_id: UUID
    let conversation_id: UUID?
    let after_seq: Int?
}

struct ConversationRenameRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationRenameRequest

    let request_id: UUID
    let conversation_id: UUID
    let title: String?
}

struct ConversationTitleRegenerateRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationTitleRegenerateRequest

    let request_id: UUID
    let conversation_id: UUID
    let force: Bool
}

struct ConversationDeleteRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleteRequest

    let request_id: UUID
    let conversation_id: UUID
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




struct ConversationResponseCancelledEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseCancelled

    let conversation_id: UUID
    let response_id: UUID
    let updated_at: Date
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
    // Stop keeps the full DTO for legacy peers. Only true limits an existing row to state and error.
    let state_only: Bool?

    init(conversation_id: UUID, conversation: ConversationDTO, state_only: Bool? = nil) {
        self.conversation_id = conversation_id
        self.conversation = conversation
        self.state_only = state_only
    }
}

struct ConversationDeletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleted

    let conversation_id: UUID
}
