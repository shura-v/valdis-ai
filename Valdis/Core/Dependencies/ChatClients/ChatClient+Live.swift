import ComposableArchitecture
import Dependencies
import Foundation

extension ChatClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        inferenceSessions: InferenceSessionsClient = .noop
    ) -> Self {
        let coordinator = ChatCoordinator(
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions
        )

        return Self(
            setConversationContext: { conversationID, provider, session in
                await coordinator.setContext(
                    conversationID: conversationID,
                    provider: provider,
                    session: session
                )
            },
            submit: { itemsEvent in
                do {
                    return try await coordinator.submit(
                        itemsEvent: itemsEvent
                    )
                } catch let error as ChatCoordinator.ChatCoordinatorError {
                    throw ChatClientError(error)
                } catch let error as InferenceSessionsError {
                    throw ChatClientError(error, conversationID: itemsEvent.conversation_id)
                }
            },
            resume: { responseEvent in
                do {
                    return try await coordinator.resume(
                        responseEvent: responseEvent
                    )
                } catch let error as ChatCoordinator.ChatCoordinatorError {
                    throw ChatClientError(error)
                } catch let error as InferenceSessionsError {
                    throw ChatClientError(error, conversationID: responseEvent.conversation_id)
                }
            },
            cancelActive: { conversationID in
                await coordinator.cancel(conversationID: conversationID)
            },
            requiresConnection: { conversationID in
                await coordinator.requiresConnection(conversationID: conversationID)
            },
            reset: {
                await coordinator.reset()
            }
        )
    }
}
