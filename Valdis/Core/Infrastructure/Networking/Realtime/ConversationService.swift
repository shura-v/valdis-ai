import Foundation
import SwiftData

actor ConversationService {
    private let conversations: ConversationRepo
    private let messages: MessageRepo

    init(conversations: ConversationRepo, messages: MessageRepo) {
        self.conversations = conversations
        self.messages = messages
    }

    func recoverStreamingMessages() async {
        do {
            try await messages.cancelStreamingMessages()
        } catch {
            // Ignore recovery failures for now
        }
    }

    func createConversation(
        userMessageId: UUID,
        assistantMessageId: UUID,
        text: String,
        now: Date
    ) async throws -> (UUID, MessageDTO, MessageDTO) {
        let conversationId = UUID()
        let conversation = Conversation(
            id: conversationId,
            title: nil,
            createdAt: now,
            lastActivityAt: now
        )
        try await conversations.upsert(conversation)

        let userMessage = Message(
            id: userMessageId,
            conversationId: conversationId,
            role: .user,
            text: text,
            state: .complete,
            createdAt: now,
            updatedAt: now
        )
        try await messages.insert(userMessage)

        let assistantMessage = Message(
            id: assistantMessageId,
            conversationId: conversationId,
            role: .assistant,
            text: "",
            state: .streaming,
            createdAt: now,
            updatedAt: now
        )
        try await messages.insert(assistantMessage)

        return (
            conversationId,
            MessageDTO(snapshot: userMessage.toSnapshot()),
            MessageDTO(snapshot: assistantMessage.toSnapshot())
        )
    }

    func appendMessage(
        conversationId: UUID,
        userMessageId: UUID,
        assistantMessageId: UUID,
        text: String,
        now: Date
    ) async throws -> (MessageDTO, MessageDTO) {
        try await conversations.updateLastActivity(conversationId: conversationId, timestamp: now)

        let userMessage = Message(
            id: userMessageId,
            conversationId: conversationId,
            role: .user,
            text: text,
            state: .complete,
            createdAt: now,
            updatedAt: now
        )
        try await messages.insert(userMessage)

        let assistantMessage = Message(
            id: assistantMessageId,
            conversationId: conversationId,
            role: .assistant,
            text: "",
            state: .streaming,
            createdAt: now,
            updatedAt: now
        )
        try await messages.insert(assistantMessage)

        return (
            MessageDTO(snapshot: userMessage.toSnapshot()),
            MessageDTO(snapshot: assistantMessage.toSnapshot())
        )
    }

    func history(conversationId: UUID) async throws -> [MessageDTO] {
        let snapshots = try await messages.history(conversationId: conversationId)
        return snapshots.map(MessageDTO.init)
    }

    func messages(after messageId: UUID, conversationId: UUID) async throws -> [MessageDTO] {
        let snapshots = try await messages.messages(after: messageId, conversationId: conversationId)
        return snapshots.map(MessageDTO.init)
    }

    func message(id: UUID) async throws -> MessageDTO? {
        guard let snapshot = try await messages.getSnapshot(id) else { return nil }
        return MessageDTO(snapshot: snapshot)
    }

    func markAssistantMessage(
        messageId: UUID,
        conversationId: UUID,
        state: MessageState,
        text: String?,
        now: Date
    ) async throws -> MessageDTO? {
        guard var snapshot = try await messages.getSnapshot(messageId) else { return nil }
        snapshot = MessageSnapshot(
            id: snapshot.id,
            conversationId: snapshot.conversationId,
            role: snapshot.role,
            text: text ?? snapshot.text,
            state: state,
            createdAt: snapshot.createdAt,
            updatedAt: now
        )

        let message = Message(
            id: snapshot.id,
            conversationId: snapshot.conversationId,
            role: snapshot.role,
            text: snapshot.text,
            state: snapshot.state,
            createdAt: snapshot.createdAt,
            updatedAt: now
        )
        try await messages.update(message)
        return MessageDTO(snapshot: snapshot)
    }

    func lastAssistantMessage(in conversationId: UUID) async throws -> MessageDTO? {
        if let snapshot = try await messages.lastMessage(in: conversationId), snapshot.role == .assistant {
            return MessageDTO(snapshot: snapshot)
        }
        return nil
    }
}
