//
//  AssistantService+ConversationStore.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Combine
import Foundation

extension AssistantService {
    @MainActor
    final class ConversationStore: ObservableObject {
        @Published private(set) var state: State = .idle
        @Published private(set) var currentConversationId: UUID?
        @Published private(set) var messages: [MessageSnapshot] = []

        func setState(_ newValue: State) {
            guard state != newValue else { return }
            state = newValue
        }

        func setCurrentConversationId(_ id: UUID?) {
            guard currentConversationId != id else { return }
            currentConversationId = id
        }

        func replaceMessages(_ newMessages: [MessageSnapshot]) {
            messages = newMessages.sorted(by: Self.compareMessages)
        }

        func clearMessages() {
            if messages.isEmpty { return }
            messages.removeAll(keepingCapacity: false)
        }

        func upsert(_ message: MessageSnapshot) {
            if let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index] = message
            } else {
                messages.append(message)
            }
            messages.sort(by: Self.compareMessages)
        }

        func updateAssistantMessageText(id messageId: UUID, text: String) {
            guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
            let original = messages[index]
            messages[index] = MessageSnapshot(
                id: original.id,
                conversationId: original.conversationId,
                role: original.role,
                text: text,
                state: original.state,
                createdAt: original.createdAt,
                updatedAt: Date(),
                error: original.error
            )
        }

        func updateAssistantMessageState(
            id messageId: UUID,
            state: MessageState,
            text: String? = nil,
            error: MessageError? = nil
        ) {
            guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
            let original = messages[index]
            messages[index] = MessageSnapshot(
                id: original.id,
                conversationId: original.conversationId,
                role: original.role,
                text: text ?? original.text,
                state: state,
                createdAt: original.createdAt,
                updatedAt: Date(),
                error: error
            )
        }

        func applyError(_ payload: RealtimeErrorPayload, to messageId: UUID) {
            guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
            let original = messages[index]
            let error = MessageError(message: payload.message, details: payload.details)
            messages[index] = MessageSnapshot(
                id: original.id,
                conversationId: original.conversationId,
                role: original.role,
                text: original.text,
                state: .error,
                createdAt: original.createdAt,
                updatedAt: Date(),
                error: error
            )
        }

        var latestAssistantMessage: MessageSnapshot? {
            messages.last(where: { $0.role == .assistant })
        }

        var latestAssistantMessageIsStreaming: Bool {
            latestAssistantMessage?.state == .streaming
        }

        var currentStreamingAssistantMessageId: UUID? {
            guard let message = latestAssistantMessage, message.state == .streaming else { return nil }
            return message.id
        }

        static func compareMessages(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
            if lhs.createdAt == rhs.createdAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.createdAt < rhs.createdAt
        }
    }
}
