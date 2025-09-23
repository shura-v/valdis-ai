//
//  AssistantService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//


import Foundation
import Combine

@MainActor
public final class AssistantService: ObservableObject {

  public enum State: Equatable {
    case idle
    case speaking
    case cancelling
    case error(String)
  }

  @Published public private(set) var state: State = .idle
  @Published public private(set) var currentText: String = ""

  private let agent = RealtimeAgent()
  private var currentRunId: String?

  public init() {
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

  public func connect(url: URL) {
    agent.connect(url: url)
  }

  public func sendText(_ text: String, threadId: String? = nil) {
    state = .speaking
    currentText = ""
      let ev = ResponseCreateEvent(thread_id: threadId, message: ChatMessage(role: .user, text: text))
    agent.send(event: ev)
  }

  public func cancel() {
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
