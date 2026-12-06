//
//  ChatSelectionClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import Dependencies
import Foundation
import IssueReporting

struct LlmSelectionContext: Equatable, Sendable {
    var selection: RoleSelectionSnapshot<LLMParams>?
    var provider: ProviderSnapshot?
}

struct ChatSelectionClient: Sendable {
    var llmSelection: @Sendable () async -> RoleSelectionSnapshot<LLMParams>?
    var llmProvider: @Sendable () async -> ProviderSnapshot?
    var llmContext: @Sendable () async -> LlmSelectionContext
}

extension ChatSelectionClient {
    static let unimplemented = Self(
        llmSelection: {
            reportIssue("ChatSelectionClient.llmSelection is unimplemented")
            return nil
        },
        llmProvider: {
            reportIssue("ChatSelectionClient.llmProvider is unimplemented")
            return nil
        },
        llmContext: {
            reportIssue("ChatSelectionClient.llmContext is unimplemented")
            return LlmSelectionContext(selection: nil, provider: nil)
        }
    )
}

extension ChatSelectionClient {
    static let testValue = Self(
        llmSelection: { nil },
        llmProvider: { nil },
        llmContext: {
            LlmSelectionContext(selection: nil, provider: nil)
        }
    )
}

extension ChatSelectionClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        snapshot: @escaping @Sendable () async -> RoleSelectionRecord?,
        providerLookup: @escaping @Sendable (_ instanceId: UUID) async -> ProviderSnapshot?
    ) -> Self {
        let contextClosure: @Sendable () async -> LlmSelectionContext = {
            async let stateTask = capabilitySessions.current(.llm)
            async let recordTask = snapshot()

            let state = await stateTask
            let record = await recordTask

            let selectionSnapshot: RoleSelectionSnapshot<LLMParams>? = record.map { record in
                RoleSelectionSnapshot(
                    instanceId: record.instanceId,
                    resourceID: record.resourceID,
                    params: LLMParams.from(data: record.paramsJSON),
                    updatedAt: record.updatedAt
                )
            }

            let provider: ProviderSnapshot?
            if let selectionSnapshot, let sessionProvider = state?.provider {
                // While A retires, its session cannot serve B's model or history.
                provider = sessionProvider.id == selectionSnapshot.instanceId ? sessionProvider : nil
            } else if let selectionSnapshot {
                provider = await providerLookup(selectionSnapshot.instanceId)
            } else {
                provider = nil
            }

            return LlmSelectionContext(
                selection: selectionSnapshot,
                provider: provider
            )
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
