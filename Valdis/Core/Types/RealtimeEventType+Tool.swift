//
//  RealtimeEvent+Tool.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct ToolExecuteResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteResult

    let request_id: UUID
    let conversation_id: UUID
    let response_id: UUID
    let tool_call_id: UUID
    let tool_name: String
    let recoverable: Bool
    let output: JSONValue?
    let error: RealtimeErrorPayload?

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case response_id
        case tool_call_id
        case tool_name
        case recoverable
        case output
        case error
    }

    init(
        request_id: UUID,
        conversation_id: UUID,
        response_id: UUID,
        tool_call_id: UUID,
        tool_name: String,
        recoverable: Bool,
        output: JSONValue?,
        error: RealtimeErrorPayload?
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.response_id = response_id
        self.tool_call_id = tool_call_id
        self.tool_name = tool_name
        self.recoverable = recoverable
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
        recoverable = try container.decodeIfPresent(Bool.self, forKey: .recoverable) ?? false
        output = try container.decodeIfPresent(JSONValue.self, forKey: .output)
        error = try container.decodeIfPresent(RealtimeErrorPayload.self, forKey: .error)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(response_id, forKey: .response_id)
        try container.encode(tool_call_id, forKey: .tool_call_id)
        try container.encode(tool_name, forKey: .tool_name)
        try container.encode(recoverable, forKey: .recoverable)
        try container.encodeIfPresent(output, forKey: .output)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

struct ToolExecuteErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteError

    let request_id: UUID
    let conversation_id: UUID
    let response_id: UUID
    let tool_call_id: UUID
    let tool_name: String
    let error: RealtimeErrorPayload
}



struct ClientToolsUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.clientToolsUpdated

    let request_id: UUID
    let tools_enabled: Bool
    let use_server_tools: Bool
    let tools: [ToolDefinitionDTO]
}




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

struct ToolExecuteAbortEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.toolExecuteAbort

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

