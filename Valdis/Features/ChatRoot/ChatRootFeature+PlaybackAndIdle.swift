import ComposableArchitecture
import Foundation
#if os(iOS)
    import UIKit
#endif

extension ChatRootFeature {
    func autoPlayLatestAssistantResponse(conversationID: UUID, surface: ChatSurface) -> Effect<Action> {
        .run { [messages] send in
            do {
                let latestMessages = try await messages.latestMessages(conversationID, 1)
                guard let latestMessage = latestMessages.last,
                      latestMessage.role == .assistant,
                      latestMessage.kind == .chat
                else { return }
                let trimmed = latestMessage.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return }
                let key = PlaybackKey(
                    conversationID: conversationID,
                    surface: surface,
                    messageID: latestMessage.id,
                    text: trimmed
                )
                Self.logger.info(
                    "Autoplay prepared",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString),
                        "messageId": .string(latestMessage.id.uuidString),
                        "surface": .string("\(surface)")
                    ]
                )
                await send(.speech(.setPlaybackKey(key)))
            } catch {
                Self.logger.warning(
                    "Failed to auto play assistant response",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }

    func handleStreamingFinished(conversationID: UUID, state: inout State) -> Effect<Action> {
        guard state.conversation.activeConversationId == conversationID else {
            Self.logger.debug(
                "Skipping autoplay for inactive conversation",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "activeConversationId": .string(state.conversation.activeConversationId?.uuidString ?? "nil")
                ]
            )
            return .none
        }
        let shouldAutoPlay = state.isAvatarSurfaceActive
            || (state.surface == .messages && state.audio.isRecording)
        guard shouldAutoPlay else {
            Self.logger.info(
                "Autoplay skipped by guard",
                metadata: [
                    "conversationId": .string(conversationID.uuidString),
                    "surface": .string("\(state.surface)"),
                    "isRecording": .string("\(state.audio.isRecording)"),
                    "voiceEnabled": .string("\(state.isAvatarSurfaceActive)")
                ]
            )
            return .none
        }
        Self.logger.info(
            "Autoplay triggered",
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "surface": .string("\(state.surface)"),
                "isRecording": .string("\(state.audio.isRecording)"),
                "avatarSurfaceActive": .string("\(state.isAvatarSurfaceActive)")
            ]
        )
        return .send(.autoPlayLatestAssistant(conversationID))
    }

    func updateWasStreaming(
        _ state: inout State,
        conversationID: UUID,
        newState: ConversationState
    ) -> Effect<Action> {
        guard state.conversation.activeConversationId == conversationID else { return .none }
        let wasStreaming = state.wasStreaming
        state.wasStreaming = newState == .streaming
        guard wasStreaming, newState == .idle else { return .none }
        Self.logger.info(
            "Streaming finished; evaluating autoplay",
            metadata: [
                "conversationId": .string(conversationID.uuidString),
                "surface": .string("\(state.surface)"),
                "isRecording": .string("\(state.audio.isRecording)"),
                "avatarSurfaceActive": .string("\(state.isAvatarSurfaceActive)")
            ]
        )
        return handleStreamingFinished(conversationID: conversationID, state: &state)
    }

    func captureIdleTimerBaseline() -> Effect<Action> {
        #if os(iOS)
            .run { send in
                let value = await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled
                }
                await send(._setIdleTimerBaseline(value))
            }
        #else
            .none
        #endif
    }

    func restoreIdleTimer(state: State) -> Effect<Action> {
        #if os(iOS)
            guard let baseline = state.initialIdleTimerDisabled else { return .none }
            return .run { _ in
                await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled = baseline
                }
            }
        #else
            .none
        #endif
    }

    func updateIdleTimer(state: State) -> Effect<Action> {
        #if os(iOS)
            guard let baseline = state.initialIdleTimerDisabled else { return .none }
            let shouldKeepAwake = state.audio.isStarting
                || (state.isAvatarSurfaceActive && (state.audio.isRecording || state.speech.status != .idle))
            let target = shouldKeepAwake ? true : baseline
            return .run { _ in
                await MainActor.run {
                    UIApplication.shared.isIdleTimerDisabled = target
                }
            }
        #else
            .none
        #endif
    }
}

func promptMode(forChatSurface isAvatarSurfaceActive: Bool) -> PromptMode {
    isAvatarSurfaceActive ? .voice : .text
}
