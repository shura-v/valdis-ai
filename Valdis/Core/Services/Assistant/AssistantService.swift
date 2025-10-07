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
        cancelledRunIds.insert(runId)
        currentRunId = nil
        pendingUserText = nil
        pendingSelection = nil
        currentText = ""
        let ev = ResponseCancelEvent(response_id: runId)
        agent.send(event: ev)
        state = .idle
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
                currentText = ev.text
            }
        case .responseCompleted:
            if let ev = event as? ResponseCompletedEvent {
                if cancelledRunIds.remove(ev.response_id) != nil {
                    return
                }
                guard ev.response_id == currentRunId else { return }
                state = .idle
                currentRunId = nil
                persistHistoryIfNeeded()
            }
        case .error, .responseError:
            if let ev = event as? ErrorEvent {
                state = .error(Self.localizedMessage(for: ev))
            } else if let ev = event as? ResponseErrorEvent {
                state = .error("Assistant run failed for response \(ev.response_id)")
            }
            currentRunId = nil
            pendingUserText = nil
            pendingSelection = nil
        default:
            break
        }
    }

    private static func localizedMessage(for event: ErrorEvent) -> String {
        let candidates = [
            event.details["localized_description"],
            event.details["localizedDescription"],
            event.details["message_localized"],
            event.details["messageLocalized"],
            event.details["error_description"],
            event.details["errorDescription"],
            event.details["message"]
        ]

        for candidate in candidates {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }

        return event.message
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
