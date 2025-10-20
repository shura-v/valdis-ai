//
//  RealtimeAgentEventBridge.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-09.
//

import SwiftUI

/// Bridges `RealtimeAgent` async streams into the SwiftUI view tree.
@available(*, deprecated, message: "Logic will be moved to WorkflowRuntime")
struct RealtimeAgentEventBridge<Content: View>: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    @ObservedObject private var coordinator: RealtimeAgentEventBridgeCoordinator

    let content: () -> Content

    init(
        coordinator: RealtimeAgentEventBridgeCoordinator,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._coordinator = ObservedObject(wrappedValue: coordinator)
        self.content = content
    }

    var body: some View {
        content()
            .onAppear {
                coordinator.activate(
                    chatConversationService: chatConversationService,
                    chatListService: chatListService
                )
            }
            .onDisappear {
                coordinator.deactivate()
            }
    }
}

@MainActor
final class RealtimeAgentEventBridgeCoordinator: ObservableObject {
    private let agent: any RealtimeAgentProtocol
    private var subscriberCount = 0

    private var eventsTask: Task<Void, Never>?
    private var openedTask: Task<Void, Never>?
    private var closedTask: Task<Void, Never>?

    init(agent: any RealtimeAgentProtocol) {
        self.agent = agent
    }

    func activate(chatConversationService: ChatConversationService, chatListService: ChatListService) {
        subscriberCount += 1
        guard subscriberCount == 1 else { return }

        eventsTask = Task {
            for await event in agent.events() {
                await MainActor.run {
                    chatConversationService.handleAgentEvent(event)
                }
            }
        }

        openedTask = Task {
            for await _ in agent.opened() {
                await MainActor.run {
                    chatListService.handleAgentOpened()
                    chatConversationService.handleAgentOpened()
                }
            }
        }

        closedTask = Task {
            for await _ in agent.closed() {
                await MainActor.run {
                    chatConversationService.handleAgentClosed()
                }
            }
        }
    }

    func deactivate() {
        guard subscriberCount > 0 else { return }
        subscriberCount -= 1
        guard subscriberCount == 0 else { return }

        eventsTask?.cancel()
        eventsTask = nil

        openedTask?.cancel()
        openedTask = nil

        closedTask?.cancel()
        closedTask = nil
    }
}
