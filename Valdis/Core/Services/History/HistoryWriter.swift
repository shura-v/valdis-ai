//
//  HistoryWriter.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-25.
//

import Foundation

actor HistoryWriter {
    private let conversations: ConversationRepo
    private let messages: MessageRepo

    private struct ConversationMetadata {
        let id: UUID
        let createdAt: Date
        var title: String
    }

    private var activeConversation: ConversationMetadata?

    init(conversations: ConversationRepo, messages: MessageRepo) {
        self.conversations = conversations
        self.messages = messages
    }

    func record(
        userText: String,
        assistantText: String,
        selection: RoleSelectionSnapshot<LLMParams>?
    ) async throws {
        let metadata = try await ensureConversation()
        let now = Date()

        let conversation = Conversation(
            id: metadata.id,
            title: metadata.title,
            createdAt: metadata.createdAt,
            updatedAt: now,
            summary: ""
        )
        try await conversations.upsert(conversation)

        let userMessage = Message(
            conversationId: metadata.id,
            role: .user,
            text: userText,
            state: .complete,
            createdAt: now
        )
        try await messages.insert(userMessage)

        let assistantMessage = Message(
            conversationId: metadata.id,
            role: .assistant,
            text: assistantText,
            state: .complete,
            createdAt: now.addingTimeInterval(0.001),
            usedInstanceId: selection?.instanceId ?? UUID.null,
            usedResourceId: selection?.resourceID ?? ""
        )
        try await messages.insert(assistantMessage)
    }

    private func ensureConversation() async throws -> ConversationMetadata {
        if let conversation = activeConversation {
            return conversation
        }

        let conversation = Conversation()
        conversation.touch()
        try await conversations.upsert(conversation)

        let metadata = ConversationMetadata(
            id: conversation.id,
            createdAt: conversation.createdAt,
            title: conversation.title
        )
        activeConversation = metadata
        return metadata
    }
}
