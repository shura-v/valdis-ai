import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
extension ChatConversationFeatureHistoryTests {
    func testRetryActiveInferenceStartsLocalResponse() async {
        let conversationID = UUID()
        let userMessageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "llama3",
            params: nil,
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let uuidValues = LockIsolated([UUID(), UUID()])
        let timestamp = Date()
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: []
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in
                [
                    MessageSnapshot(
                        id: userMessageID,
                        conversationId: conversationID,
                        seq: 1,
                        isDeleted: false,
                        role: .user,
                        text: "Hello",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                ]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                presentedError: "Failure",
                activeConversationId: conversationID,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub()
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.localMessageFacet = LocalMessageFacetClient(
                ingest: { _ in },
                startResponse: { request in
                    startRequests.withValue { $0.append(request) }
                },
                submit: { _ in },
                edit: { _ in },
                cancelActiveInference: { _ in },
                regenerateTitle: { _, _ in .started }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

        await store.receive(._retryActiveInferenceNoPending)

        await store.finish()

        let capturedRequests = startRequests.withValue { value -> [LocalMessageRequest] in
            let snapshot = value
            return snapshot
        }
        XCTAssertEqual(capturedRequests.count, 1)
        XCTAssertEqual(capturedRequests.first?.conversationID, conversationID)
        XCTAssertEqual(capturedRequests.first?.replyTo, userMessageID)
        XCTAssertEqual(capturedRequests.first?.items.count, 0)
        XCTAssertEqual(capturedRequests.first?.model, "llama3")
        XCTAssertEqual(capturedRequests.first?.expectedProvider, provider)
    }

    func testRetryActiveInferenceIgnoresTempHistoryForLocalProvider() async {
        let conversationID = UUID()
        let userMessageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "llama3",
            params: nil,
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let timestamp = Date()
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: []
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in
                [
                    MessageSnapshot(
                        id: userMessageID,
                        conversationId: conversationID,
                        seq: 1,
                        isDeleted: false,
                        role: .user,
                        text: "Hello",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                ]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                presentedError: "Failure",
                activeConversationId: conversationID,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub()
            $0.chatSelection = selectionClient
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.localMessageFacet = LocalMessageFacetClient(
                ingest: { _ in },
                startResponse: { request in
                    startRequests.withValue { $0.append(request) }
                },
                submit: { _ in },
                edit: { _ in },
                cancelActiveInference: { _ in },
                regenerateTitle: { _, _ in .started }
            )
        }

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

        await store.receive(._retryActiveInferenceNoPending)

        await store.finish()

        let capturedRequests = startRequests.withValue { value -> [LocalMessageRequest] in
            value
        }
        XCTAssertEqual(capturedRequests.count, 1)
        XCTAssertEqual(capturedRequests.first?.conversationID, conversationID)
        XCTAssertEqual(capturedRequests.first?.replyTo, userMessageID)
        XCTAssertEqual(capturedRequests.first?.items.count, 0)
        XCTAssertEqual(capturedRequests.first?.model, "llama3")
    }

    func testRetryActiveInferenceRequestsHistorySyncForServerProvider() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "gpt-4",
            params: nil,
            updatedAt: Date()
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )
        let pendingMessage = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "Hello pending",
            createdAt: Date(),
            updatedAt: Date()
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _, _, _ in [pendingMessage] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: true,
                historyPhase: .idle,
                sessionState: SessionState(
                    capability: .llm,
                    provider: provider,
                    phase: .connected,
                    failure: nil
                )
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub()
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
        }

        await store.send(.retryActiveInference)

        await store.receive(.requestHistorySyncForResponseCreate) {
            $0.isSending = true
            $0.shouldCreateServerResponseAfterHistorySync = true
        }

        await store.receive(.requestHistorySync) {
            $0.historyPhase = .syncing
        }

        await store.receive(._historySyncFinished(conversationID, .skipped)) {
            $0.historyPhase = .idle
            $0.isSending = false
            $0.shouldCreateServerResponseAfterHistorySync = false
        }

        await store.finish()
    }

}
