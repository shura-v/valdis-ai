//
//  RealtimeAgentEventBridge.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-09.
//

import SwiftUI

/// Bridges `RealtimeAgent` async streams into the SwiftUI view tree using `.task` modifiers.
///
/// Compared to handling the streams inside `ChatConversationService`, driving the loops from the
/// view keeps lifecycle and cancellation bound to the UI hierarchy (the "SwiftUI way"). It also
/// keeps the transient stream handles in light-weight `@State` storage and makes it obvious where
/// the consumption happens. The service-managed approach still has merits (centralised logic,
/// minimal view surface area), but it hides cancellation semantics and can leave long-lived tasks
/// running even when the UI hierarchy disappears.
struct RealtimeAgentEventBridge<Content: View>: View {
    @EnvironmentObject private var agent: RealtimeAgent
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService

    @State private var eventsToken = UUID()
    @State private var openedToken = UUID()
    @State private var closedToken = UUID()

    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
            .task(id: eventsToken) {
                for await event in agent.events() {
                    await MainActor.run {
                        chatConversationService.handleAgentEvent(event)
                    }
                }
            }
            .task(id: openedToken) {
                for await _ in agent.opened() {
                    await MainActor.run {
                        chatListService.handleAgentOpened()
                        chatConversationService.handleAgentOpened()
                    }
                }
            }
            .task(id: closedToken) {
                for await _ in agent.closed() {
                    await MainActor.run {
                        chatConversationService.handleAgentClosed()
                    }
                }
            }
    }
}
