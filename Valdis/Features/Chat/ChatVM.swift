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

    func send(userText: String, in conversation: Conversation) {
        guard !userText.isEmpty else { return }
        isBusy = true

        // 1) Persist user message (complete)
        let userMsg = Message(
            id: UUID(),
            conversationId: conversation.id,
            role: .user,
            text: userText,
            state: .complete,
            createdAt: .init()
        )
        Task { try? await messages.insert(userMsg) }

        // 2) Acquire active LLM (facade + snapshot) from deps
        guard let llm = deps.acquireCurrentLLM(from: selection) else {
            isBusy = false
            return
        }
        
        // 3) Create assistant message (streaming) with snapshot used*
        let assistant = Message(
            id: UUID(),
            conversationId: conversation.id,
            role: .assistant,
            text: "",
            state: .streaming,
            createdAt: .init(),
            retryOfMessageId: UUID.null,
            usedInstanceId: llm.instanceId,
            usedResourceId: llm.resourceID
        )
        Task { try? await messages.insert(assistant) }

        // 4) Build context + start stream in async task
        let convoSummary = conversation.summary
        Task {
            let promptParts = await self.buildContext(summary: convoSummary, newUserText: userText)

            let (streamId, stream) = await llm.facade.startStreamingCompletion(
                model: llm.resourceID,
                promptParts: promptParts
            )
            self.inflight[streamId] = (assistant.id, llm.facade)

            do {
                for try await ev in stream {
                    switch ev {
                    case .token(let tk):
                        assistant.text += tk.textChunk
                        try? await self.messages.update(assistant)
                    case .done:
                        assistant.state = .complete
                        try? await self.messages.update(assistant)
                        self.inflight.removeValue(forKey: streamId)
                        self.isBusy = false
                    }
                }
            } catch is CancellationError {
                assistant.state = .cancelled
                try? await self.messages.update(assistant)
                self.inflight.removeValue(forKey: streamId)
                self.isBusy = false
            } catch {
                assistant.state = .error
                try? await self.messages.update(assistant)
                self.inflight.removeValue(forKey: streamId)
                self.isBusy = false
            }
        }
    }

    func cancel(streamId: UUID) async {
        if let entry = inflight[streamId] {
            await entry.llm.cancel(streamId: streamId)
            inflight.removeValue(forKey: streamId)
        }
    }

    func retry(original assistantId: UUID) {
        Task {
            guard let original = try? await messages.getSnapshot(assistantId) else { return }
            let convoId = original.conversationId

            // Choose model for retry
            guard let llm = deps.acquireCurrentLLM(from: selection) else {
                // No active selection → treat as UI error only; do not create a retry message
                return
            }

            // Create new assistant linked via retryOfMessageId
            let retryMsg = Message(
                id: UUID(),
                conversationId: convoId,
                role: .assistant,
                text: "",
                state: .streaming,
                createdAt: .init(),
                retryOfMessageId: original.id,
                usedInstanceId: llm.instanceId,
                usedResourceId: llm.resourceID
            )
            try? await self.messages.insert(retryMsg)

            // Build context (history already in storage)
            let promptParts = await self.buildContext(summary: "", newUserText: "")

            let (streamId, stream) = await llm.facade.startStreamingCompletion(
                model: llm.resourceID,
                promptParts: promptParts
            )
            self.inflight[streamId] = (retryMsg.id, llm.facade)

            do {
                for try await ev in stream {
                    switch ev {
                    case .token(let tk):
                        retryMsg.text += tk.textChunk
                        try? await self.messages.update(retryMsg)
                    case .done:
                        retryMsg.state = .complete
                        try? await self.messages.update(retryMsg)
                        self.inflight.removeValue(forKey: streamId)
                    }
                }
            } catch is CancellationError {
                retryMsg.state = .cancelled
                try? await self.messages.update(retryMsg)
                self.inflight.removeValue(forKey: streamId)
            } catch {
                retryMsg.state = .error
                try? await self.messages.update(retryMsg)
                self.inflight.removeValue(forKey: streamId)
            }
        }
    }

    // MARK: - Tiny helpers

    private func buildContext(summary: String, newUserText: String) async -> [String] {
        var parts: [String] = []
        if !summary.isEmpty { parts.append("[summary]\n\(summary)") }
        parts.append("user: \(newUserText)")
        return parts
    }
}
