//
//  AssistantService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import Combine
import Foundation

@MainActor
final class AssistantService: ObservableObject {
    @Published public private(set) var currentMessage: ChatMessage?

    private let agent: RealtimeAgent
    private let selection: SelectionContext
    private let history: HistoryWriter
    private var currentRunId: String?
    private var cancelledRunIds: Set<String> = []
    private var pendingUserText: String?
    private var pendingSelection: RoleSelectionSnapshot<LLMParams>?

    init(
        selection: SelectionContext,
        agent: RealtimeAgent,
        historyWriter: HistoryWriter
    ) {
        self.agent = agent
        self.selection = selection
        self.history = historyWriter
        self.currentMessage = nil

        agent.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
        }
        agent.onClose = { [weak self] in
            Task { @MainActor in
                guard let message = self?.currentMessage else { return }
                var updatedMessage = message
                updatedMessage.state = .idle
                self?.currentMessage = updatedMessage
            }
        }
    }

    func sendText(_ text: String, threadId: String? = nil) {
        pendingUserText = text
        pendingSelection = selection.llm
        currentMessage = ChatMessage(role: .assistant, text: "", state: .speaking)
        let ev = ResponseCreateEvent(message: ChatMessage(role: .user, text: text))
        agent.send(event: ev)
    }

    func cancel() {
        guard let runId = currentRunId else { return }
        if var message = currentMessage {
            message.state = .cancelling
            currentMessage = message
        }
        cancelledRunIds.insert(runId)
        currentRunId = nil
        pendingUserText = nil
        pendingSelection = nil
        let ev = ResponseCancelEvent(response_id: runId)
        agent.send(event: ev)
        if var message = currentMessage {
            message.state = .idle
            message.text = ""
            currentMessage = message
        }
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .responseCreated:
            if let ev = event as? ResponseCreatedEvent {
                guard cancelledRunIds.contains(ev.response_id) == false else {
                    cancelledRunIds.remove(ev.response_id)
                    return
                }
                currentRunId = ev.response_id
            }
        case .responseOutputText:
            if let ev = event as? ResponseOutputTextEvent {
                guard ev.response_id == currentRunId else { return }
                guard var message = currentMessage else { return }
                message.text = ev.text
                message.state = .speaking
                currentMessage = message
            }
        case .responseCompleted:
            if let ev = event as? ResponseCompletedEvent {
                if cancelledRunIds.remove(ev.response_id) != nil {
                    return
                }
                guard ev.response_id == currentRunId else { return }
                guard var message = currentMessage else { return }
                message.state = .idle
                currentMessage = message
                currentRunId = nil
                persistHistoryIfNeeded(with: message)
            }
        case .error, .responseError:
            if let ev = event as? ErrorEvent {
                updateCurrentMessageForError(ev.humanMessage())
            } else if let ev = event as? ResponseErrorEvent {
                updateCurrentMessageForError("Assistant run failed for response \(ev.response_id)")
            }
            currentRunId = nil
            pendingUserText = nil
            pendingSelection = nil
        default:
            break
        }
    }

    private func updateCurrentMessageForError(_ message: String) {
        if var current = currentMessage {
            current.state = .error(message)
            currentMessage = current
        } else {
            currentMessage = ChatMessage(role: .assistant, text: "", state: .error(message))
        }
    }

    private func persistHistoryIfNeeded(with message: ChatMessage?) {
        guard let userText = pendingUserText else { return }
        let assistantText = message?.text ?? ""
        if assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingUserText = nil
            pendingSelection = nil
            return
        }
        let selectionSnapshot = pendingSelection
        pendingUserText = nil
        pendingSelection = nil

        Task {
            try? await history.record(
                userText: userText,
                assistantText: assistantText,
                selection: selectionSnapshot
            )
        }
    }
}
