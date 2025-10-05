//
//  RealtimeTypes.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

// Event payload models and enums matching the simplified OpenAI Realtime-like API
public struct ChatMessage: Codable, Hashable, Sendable {
    public var role: MessageRole
    public var text: String
    public init(role: MessageRole, text: String) {
        self.role = role
        self.text = text
    }
}
