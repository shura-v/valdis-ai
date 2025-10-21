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
    var activeConversationId: @Sendable () async -> UUID?
    var setActiveConversationId: @Sendable (_ id: UUID?) async -> Void
}

extension ChatSettingsClient {
    static let unimplemented = Self(
        activeConversationId: {
            XCTFail("ChatSettingsClient.activeConversationId is unimplemented")
            return nil
        },
        setActiveConversationId: { _ in
            XCTFail("ChatSettingsClient.setActiveConversationId is unimplemented")
        }
    )
}

extension ChatSettingsClient {
    static func live(settings: AppSettings) -> Self {
        Self(
            activeConversationId: {
                await MainActor.run { settings.activeConversationId }
            },
            setActiveConversationId: { id in
                await MainActor.run {
                    settings.activeConversationId = id
                }
            }
        )
    }
}

private enum ChatSettingsClientKey: DependencyKey {
    static let liveValue = ChatSettingsClient.unimplemented
}

extension DependencyValues {
    var chatSettings: ChatSettingsClient {
        get { self[ChatSettingsClientKey.self] }
        set { self[ChatSettingsClientKey.self] = newValue }
    }
}
