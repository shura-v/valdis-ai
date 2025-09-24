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

    private let deps: AppDependencies
    private let agent: RealtimeAgent
    private var currentRunId: String?

    init(deps: AppDependencies, agent: RealtimeAgent) {
        self.deps = deps
        self.agent = agent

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
        let ev = ResponseCreateEvent(thread_id: threadId, message: ChatMessage(role: .user, text: text))
        agent.send(event: ev)
    }

    func cancel() {
        guard let runId = currentRunId else { return }
        state = .cancelling
        let ev = ResponseCancelEvent(run_id: runId)
        agent.send(event: ev)
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .responseCreated:
            if let ev = event as? ResponseCreatedEvent {
                currentRunId = ev.run_id
            }
        case .responseOutputTextDelta:
            if let ev = event as? OutputTextDeltaEvent {
                currentText.append(ev.text)
            }
        case .responseCompleted:
            state = .idle
            currentRunId = nil
        case .responseError:
            if let ev = event as? ResponseErrorEvent {
                state = .error(ev.message)
            }
            currentRunId = nil
        default:
            break
        }
    }
}
