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
    var llmProviderDescriptor: @Sendable () async -> ProviderDescriptor?
}

extension ChatSelectionClient {
    static let unimplemented = Self(
        llmSelection: {
            XCTFail("ChatSelectionClient.llmSelection is unimplemented")
            return nil
        },
        llmProviderDescriptor: {
            XCTFail("ChatSelectionClient.llmProviderDescriptor is unimplemented")
            return nil
        }
    )
}

extension ChatSelectionClient {
    static let testValue = Self(
        llmSelection: { nil },
        llmProviderDescriptor: { nil }
    )
}

extension ChatSelectionClient {
    static func live(selection: SelectionContext) -> Self {
        Self(
            llmSelection: {
                await MainActor.run { selection.llm }
            },
            llmProviderDescriptor: {
                await MainActor.run {
                    ProviderDescriptor(provider: selection.llmProvider)
                }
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
