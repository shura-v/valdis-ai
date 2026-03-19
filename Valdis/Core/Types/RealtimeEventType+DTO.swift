import Foundation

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
        case last_app_error_code
        case state
        case is_deleted
    }

    let id: UUID
    let title: String?
    let created_at: Date
    let last_activity_at: Date
    let last_error_message: String
    let last_app_error_code: String?
    let state: ConversationState
    let is_deleted: Bool

    init(
        id: UUID,
        title: String?,
        created_at: Date,
        last_activity_at: Date,
        last_error_message: String = "",
        last_app_error_code: String? = nil,
        state: ConversationState,
        is_deleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.created_at = created_at
        self.last_activity_at = last_activity_at
        self.last_error_message = last_error_message
        self.last_app_error_code = last_app_error_code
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
        self.last_app_error_code = try container.decodeIfPresent(String.self, forKey: .last_app_error_code)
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
        try container.encodeIfPresent(last_app_error_code, forKey: .last_app_error_code)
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
            last_app_error_code: snapshot.lastAppErrorCode?.stableCode,
            state: snapshot.state,
            is_deleted: snapshot.isDeleted
        )
    }
}


struct ToolDefinitionDTO: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let display_name: String
    let description: String
    let input_schema: JSONValue
    let enabled: Bool
    let is_device_only: Bool
    let execution_policy: ToolExecutionPolicyDTO
    let system_instruction: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case display_name
        case description
        case input_schema
        case enabled
        case is_device_only
        case execution_policy
        case system_instruction
    }

    init(
        id: String,
        name: String,
        display_name: String,
        description: String,
        input_schema: JSONValue,
        enabled: Bool,
        is_device_only: Bool = false,
        execution_policy: ToolExecutionPolicyDTO = .init(),
        system_instruction: String? = nil
    ) {
        self.id = id
        self.name = name
        self.display_name = display_name
        self.description = description
        self.input_schema = input_schema
        self.enabled = enabled
        self.is_device_only = is_device_only
        self.execution_policy = execution_policy
        self.system_instruction = system_instruction
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        display_name = try container.decode(String.self, forKey: .display_name)
        description = try container.decode(String.self, forKey: .description)
        input_schema = try container.decode(JSONValue.self, forKey: .input_schema)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        is_device_only = try container.decodeIfPresent(Bool.self, forKey: .is_device_only) ?? false
        execution_policy = try container.decodeIfPresent(ToolExecutionPolicyDTO.self, forKey: .execution_policy) ?? .init()
        system_instruction = try container.decodeIfPresent(String.self, forKey: .system_instruction)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(display_name, forKey: .display_name)
        try container.encode(description, forKey: .description)
        try container.encode(input_schema, forKey: .input_schema)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(is_device_only, forKey: .is_device_only)
        try container.encode(execution_policy, forKey: .execution_policy)
        try container.encodeIfPresent(system_instruction, forKey: .system_instruction)
    }
}
