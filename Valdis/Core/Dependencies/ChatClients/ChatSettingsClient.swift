//
//  ChatSettingsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import IssueReporting

struct ChatSettingsClient: Sendable {
    var activeConversationId: @Sendable @MainActor () -> UUID?
    var setActiveConversationId: @Sendable @MainActor (_ id: UUID?) async -> Void
    var isAvatarSurfaceActive: @Sendable @MainActor () -> Bool
    var setAvatarActive: @Sendable @MainActor (_ enabled: Bool) async -> Void
}

extension ChatSettingsClient {
    static let unimplemented = Self(
        activeConversationId: {
            reportIssue("ChatSettingsClient.activeConversationId is unimplemented")
            return nil
        },
        setActiveConversationId: { _ in
            reportIssue("ChatSettingsClient.setActiveConversationId is unimplemented")
        },
        isAvatarSurfaceActive: {
            reportIssue("ChatSettingsClient.isAvatarSurfaceActive is unimplemented")
            return false
        },
        setAvatarActive: { _ in
            reportIssue("ChatSettingsClient.setAvatarActive is unimplemented")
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
                store.activeConversationId
            },
            setActiveConversationId: { id in
                store.send(.setActiveConversationId(id))
            },
            isAvatarSurfaceActive: {
                store.isAvatarSurfaceActive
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
