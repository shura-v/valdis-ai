import SwiftUI
import Observation
import Foundation
import SwiftData

@MainActor
final class ChatVM: ObservableObject {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let conversations: ConversationRepo
    private let messages: MessageRepo
    private var inflight: [UUID: (assistantMessageId: UUID, llm: any LLMFacadeType)] = [:] // streamId -> (assistantId, facade)

    @Published var isBusy = false

    init(deps: AppDependencies, selection: SelectionContext, conversations: ConversationRepo, messages: MessageRepo) {
        self.deps = deps
        self.selection = selection
        self.conversations = conversations
        self.messages = messages
    }

    private func buildPromptParts(newUserText: String) async -> [String] {
        var parts: [String] = []
        if !newUserText.isEmpty {
            parts.append("user: \(newUserText)")
        }
        return parts
    }
}
