//
//  ChatSelectionClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct LlmSelectionContext: Equatable, Sendable {
    var selection: RoleSelectionSnapshot<LLMParams>?
    var provider: ProviderSnapshot?
    var conversationAuthority: ConversationAuthority?
}

struct ChatSelectionClient: Sendable {
    var llmSelection: @Sendable () async -> RoleSelectionSnapshot<LLMParams>?
    var llmProvider: @Sendable () async -> ProviderSnapshot?
    var llmContext: @Sendable () async -> LlmSelectionContext
}

extension ChatSelectionClient {
    static let unimplemented = Self(
        llmSelection: {
            XCTFail("ChatSelectionClient.llmSelection is unimplemented")
            return nil
        },
        llmProvider: {
            XCTFail("ChatSelectionClient.llmProvider is unimplemented")
            return nil
        },
        llmContext: {
            XCTFail("ChatSelectionClient.llmContext is unimplemented")
            return LlmSelectionContext(selection: nil, provider: nil, conversationAuthority: nil)
        }
    )
}

extension ChatSelectionClient {
    static let testValue = Self(
        llmSelection: { nil },
        llmProvider: { nil },
        llmContext: {
            LlmSelectionContext(selection: nil, provider: nil, conversationAuthority: nil)
        }
    )
}

extension ChatSelectionClient {
    static func live(selection: SelectionContext) -> Self {
        let contextClosure: @Sendable () async -> LlmSelectionContext = {
            await MainActor.run {
                let snapshot = selection.llm
                let provider = selection.llmProvider
                let authority = selection.llmConversationAuthority ?? provider?.conversationAuthority
                return LlmSelectionContext(
                    selection: snapshot,
                    provider: provider,
                    conversationAuthority: authority
                )
            }
        }

        return Self(
            llmSelection: {
                let context = await contextClosure()
                return context.selection
            },
            llmProvider: {
                let context = await contextClosure()
                return context.provider
            },
            llmContext: contextClosure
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
