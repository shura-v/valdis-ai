//
//  AssistantService+ConversationListStore.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Combine
import Foundation

extension AssistantService {
    @MainActor
    final class ConversationListStore: ObservableObject {
        @Published private(set) var state: ConversationListState = .idle
        @Published private(set) var conversations: [ConversationSummary] = []

        func setState(_ newValue: ConversationListState) {
            guard state != newValue else { return }
            state = newValue
        }

        func replace(_ items: [ConversationSummary]) {
            conversations = items.sorted(by: Self.compare)
        }

        func upsert(_ summary: ConversationSummary) {
            if let index = conversations.firstIndex(where: { $0.id == summary.id }) {
                conversations[index] = summary
            } else {
                conversations.append(summary)
            }
            conversations.sort(by: Self.compare)
        }

        func setState(_ state: ConversationSummary.UIState, for conversationId: UUID) {
            guard let index = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
            if conversations[index].state != state {
                conversations[index].state = state
            }
        }

        func remove(_ id: UUID) {
            conversations.removeAll(where: { $0.id == id })
        }

        @discardableResult
        func markActivity(conversationId: UUID, lastActivityAt: Date) -> Bool {
            guard let index = conversations.firstIndex(where: { $0.id == conversationId }) else { return false }
            var summary = conversations[index]
            if lastActivityAt > summary.lastActivityAt {
                summary.lastActivityAt = lastActivityAt
                conversations[index] = summary
                conversations.sort(by: Self.compare)
            }
            return true
        }

        func title(for conversationId: UUID?) -> String {
            guard let conversationId else { return "New chat" }
            return conversations.first(where: { $0.id == conversationId })?.displayTitle ?? "New chat"
        }

        private static func compare(
            _ lhs: ConversationSummary,
            _ rhs: ConversationSummary
        ) -> Bool {
            if lhs.lastActivityAt != rhs.lastActivityAt {
                return lhs.lastActivityAt > rhs.lastActivityAt
            }
            return lhs.createdAt > rhs.createdAt
        }
    }
}
