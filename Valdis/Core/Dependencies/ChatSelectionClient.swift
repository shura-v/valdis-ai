//
//  ChatSelectionClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatSelectionClient: Sendable {
    var llmSelection: @Sendable () async -> RoleSelectionSnapshot<LLMParams>?
}

extension ChatSelectionClient {
    static let unimplemented = Self(
        llmSelection: {
            XCTFail("ChatSelectionClient.llmSelection is unimplemented")
            return nil
        }
    )
}

extension ChatSelectionClient {
    static let testValue = Self(
        llmSelection: { nil }
    )
}

extension ChatSelectionClient {
    static func live(selection: SelectionContext) -> Self {
        Self(
            llmSelection: {
                await MainActor.run { selection.llm }
            }
        )
    }
}

private enum ChatSelectionClientKey: DependencyKey {
    static let liveValue = ChatSelectionClient.unimplemented
    static let testValue = ChatSelectionClient.testValue
}

extension DependencyValues {
    var chatSelection: ChatSelectionClient {
        get { self[ChatSelectionClientKey.self] }
        set { self[ChatSelectionClientKey.self] = newValue }
    }
}
