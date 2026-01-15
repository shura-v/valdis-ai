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
    var isAvatarSurfaceActive: @Sendable @MainActor () -> Bool
    var setAvatarActive: @Sendable @MainActor (_ enabled: Bool) async -> Void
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
        isAvatarSurfaceActive: {
            XCTFail("ChatSettingsClient.isAvatarSurfaceActive is unimplemented")
            return false
        },
        setAvatarActive: { _ in
            XCTFail("ChatSettingsClient.setAvatarActive is unimplemented")
        }
    )
}

extension ChatSettingsClient {
    static let testValue = Self(
        activeConversationId: { nil },
        setActiveConversationId: { _ in },
        isAvatarSurfaceActive: { false },
        setAvatarActive: { _ in }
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
            isAvatarSurfaceActive: {
                store.withState(\.isAvatarSurfaceActive)
            },
            setAvatarActive: { enabled in
                store.send(.setAvatarActive(enabled))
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
