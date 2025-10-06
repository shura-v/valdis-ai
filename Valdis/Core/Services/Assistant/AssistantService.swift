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
    enum State: Equatable {
        case idle
        case speaking
        case cancelling
        case error(String)
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var currentText: String = ""

    private let agent: RealtimeAgent
    private let selection: SelectionContext
    private let history: HistoryWriter
    private var currentRunId: String?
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

        agent.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
        }
        agent.onClose = { [weak self] in
            Task { @MainActor in
                self?.state = .idle
            }
        }
    }

    func sendText(_ text: String, threadId: String? = nil) {
        state = .speaking
        currentText = ""
        pendingUserText = text
        pendingSelection = selection.llm
        let ev = ResponseCreateEvent(message: ChatMessage(role: .user, text: text))
        agent.send(event: ev)
    }

    func cancel() {
        guard let runId = currentRunId else { return }
        state = .cancelling
        let ev = ResponseCancelEvent(response_id: runId)
        agent.send(event: ev)
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .responseCreated:
            if let ev = event as? ResponseCreatedEvent {
                currentRunId = ev.response_id
            }
        case .responseOutputText:
            if let ev = event as? ResponseOutputTextEvent {
                currentText = ev.text
            }
        case .responseCompleted:
            state = .idle
            currentRunId = nil
            persistHistoryIfNeeded()
        case .error:
            if let ev = event as? ErrorEvent {
                state = .error(ev.message)
            }
            currentRunId = nil
            pendingUserText = nil
            pendingSelection = nil
        default:
            break
        }
    }

    private func persistHistoryIfNeeded() {
        guard let userText = pendingUserText else { return }
        let assistantText = currentText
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
