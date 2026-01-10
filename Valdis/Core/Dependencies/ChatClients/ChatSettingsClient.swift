//
//  ChatSettingsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatSettingsClient: Sendable {
    var activeConversationId: @Sendable @MainActor () -> UUID?
    var setActiveConversationId: @Sendable @MainActor (_ id: UUID?) async -> Void
    var isAudioInteractionEnabled: @Sendable @MainActor () -> Bool
    var setAudioInteractionEnabled: @Sendable @MainActor (_ enabled: Bool) async -> Void
}

extension ChatSettingsClient {
    static let unimplemented = Self(
        activeConversationId: {
            XCTFail("ChatSettingsClient.activeConversationId is unimplemented")
            return nil
        },
        setActiveConversationId: { _ in
            XCTFail("ChatSettingsClient.setActiveConversationId is unimplemented")
        },
        isAudioInteractionEnabled: {
            XCTFail("ChatSettingsClient.isAudioInteractionEnabled is unimplemented")
            return false
        },
        setAudioInteractionEnabled: { _ in
            XCTFail("ChatSettingsClient.setAudioInteractionEnabled is unimplemented")
        }
    )
}

extension ChatSettingsClient {
    static let testValue = Self(
        activeConversationId: { nil },
        setActiveConversationId: { _ in },
        isAudioInteractionEnabled: { false },
        setAudioInteractionEnabled: { _ in }
    )
}

extension ChatSettingsClient {
    static func live(store: StoreOf<AppSettingsFeature>) -> Self {
        Self(
            activeConversationId: {
                store.withState(\.activeConversationId)
            },
            setActiveConversationId: { id in
                store.send(.setActiveConversationId(id))
            },
            isAudioInteractionEnabled: {
                store.withState(\.isAudioInteractionEnabled)
            },
            setAudioInteractionEnabled: { enabled in
                store.send(.setAudioInteractionEnabled(enabled))
            }
        )
    }
}

private enum ChatSettingsClientKey: DependencyKey {
    static let liveValue = ChatSettingsClient.unimplemented
    static let testValue = ChatSettingsClient.testValue
}

extension DependencyValues {
    var chatSettings: ChatSettingsClient {
        get { self[ChatSettingsClientKey.self] }
        set { self[ChatSettingsClientKey.self] = newValue }
    }
}
