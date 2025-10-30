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
    var descriptor: ProviderDescriptor?
    var conversationAuthority: ConversationAuthority?
}

struct ChatSelectionClient: Sendable {
    var llmSelection: @Sendable () async -> RoleSelectionSnapshot<LLMParams>?
    var llmProviderDescriptor: @Sendable () async -> ProviderDescriptor?
    var llmContext: @Sendable () async -> LlmSelectionContext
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
        },
        llmContext: {
            XCTFail("ChatSelectionClient.llmContext is unimplemented")
            return LlmSelectionContext(selection: nil, descriptor: nil, conversationAuthority: nil)
        }
    )
}

extension ChatSelectionClient {
    static let testValue = Self(
        llmSelection: { nil },
        llmProviderDescriptor: { nil },
        llmContext: {
            LlmSelectionContext(selection: nil, descriptor: nil, conversationAuthority: nil)
        }
    )
}

extension ChatSelectionClient {
    static func live(selection: SelectionContext) -> Self {
        let contextClosure: @Sendable () async -> LlmSelectionContext = {
            await MainActor.run {
                let snapshot = selection.llm
                let descriptor = selection.llmProvider.map { ProviderDescriptor(provider: $0) }
                let authority = selection.llmConversationAuthority ?? descriptor?.conversationAuthority
                return LlmSelectionContext(
                    selection: snapshot,
                    descriptor: descriptor,
                    conversationAuthority: authority
                )
            }
        }

        return Self(
            llmSelection: {
                let context = await contextClosure()
                return context.selection
            },
            llmProviderDescriptor: {
                let context = await contextClosure()
                return context.descriptor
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
