//
//  DefaultContextBuilder.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//

public protocol ContextBuilder: Sendable {
    func buildContext(
        conversation: Conversation,
        recentMessages: [Message],
        newUserText: String
    ) async -> [String] // parts in order: [system?, summary?, lastK..., user]
}

public struct DefaultContextBuilder: ContextBuilder {
    public init() {}
    public func buildContext(
        conversation: Conversation,
        recentMessages: [Message],
        newUserText: String
    ) async -> [String] {
        var parts: [String] = []
        if !conversation.summary.isEmpty { parts.append("[summary]\n\(conversation.summary)") }
        // take last K=12 non-system msgs as a tiny context window
        let K = 12
        let tail = recentMessages.suffix(K).map { "\($0.role.rawValue): \($0.text)" }
        parts.append(contentsOf: tail)
        parts.append("user: \(newUserText)")
        return parts
    }
}
