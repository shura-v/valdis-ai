import Foundation

protocol LlmConversationsFacet: Sendable {
    func createConversation(id: UUID, title: String?) async throws
    func deleteConversation(id: UUID) async throws
}
