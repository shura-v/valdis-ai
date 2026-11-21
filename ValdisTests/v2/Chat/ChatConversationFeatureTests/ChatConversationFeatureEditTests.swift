import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureEditTests: XCTestCase {
    func testServerBackedSubmitEditSendsRequestAndCancelsEditing() async {
        let conversationID = UUID()
        let messageID = UUID()
        let requestID = UUID()
        let responseID = UUID()
        let attachmentID = UUID()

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
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let editRequests = LockIsolated<[ServerBackedMessageEditRequest]>([])
        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            edit: { request in
                editRequests.withValue { $0.append(request) }
            },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let uuidValues = LockIsolated([requestID, responseID])
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                presentedError: "Old error",
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
            $0.appSettings = AppSettingsDependency.live(
                store: Store(
                    initialState: AppSettingsFeature.State(
                        useMacInferenceSettingsForServerBacked: false,
                        globalSystemPrompt: "client-global-prompt"
                    )
                ) {
                    AppSettingsFeature()
                }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.submitEdit(text: "  Edited message  ", attachmentIDs: [attachmentID])) {
            $0.presentedError = nil
            $0.editSubmissionPhase = .validating
        }

        await store.receive(._editValidated(text: "Edited message", attachmentIDs: [attachmentID], provider: provider, selection: selection)) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .requestInFlight
        }

        await store.receive(._editRequestSucceeded) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .idle
            $0.presentedError = nil
        }

        await store.finish()

        let requests = editRequests.withValue { $0 }
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else {
            XCTFail("Expected edit request")
            return
        }
        XCTAssertEqual(request.conversationID, conversationID)
        XCTAssertEqual(request.messageID, messageID)
        XCTAssertEqual(request.text, "Edited message")
        XCTAssertEqual(request.attachmentIDs, [attachmentID])
        XCTAssertEqual(request.requestID, requestID)

        guard let envelope = request.createResponse else {
            XCTFail("Expected response envelope")
            return
        }
        XCTAssertEqual(envelope.reply_to, messageID)
        XCTAssertEqual(envelope.model, selection.resourceID)
        XCTAssertEqual(envelope.prompt_mode, .text)
        XCTAssertEqual(envelope.response_id, responseID)
        XCTAssertEqual(envelope.global_system_prompt, "client-global-prompt")
    }

    func testServerBackedSubmitEditOmitsGlobalPromptWhenServerInferenceSettingsEnabled() async {
        let conversationID = UUID()
        let messageID = UUID()
        let requestID = UUID()
        let responseID = UUID()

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
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let editRequests = LockIsolated<[ServerBackedMessageEditRequest]>([])
        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            edit: { request in
                editRequests.withValue { $0.append(request) }
            },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let uuidValues = LockIsolated([requestID, responseID])
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
            $0.appSettings = AppSettingsDependency.live(
                store: Store(
                    initialState: AppSettingsFeature.State(
                        useMacInferenceSettingsForServerBacked: true,
                        globalSystemPrompt: "client-global-prompt"
                    )
                ) {
                    AppSettingsFeature()
                }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.submitEdit(text: "Edited", attachmentIDs: [])) {
            $0.editSubmissionPhase = .validating
        }

        await store.receive(._editValidated(text: "Edited", attachmentIDs: [], provider: provider, selection: nil)) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .requestInFlight
        }

        await store.receive(._editRequestSucceeded) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .idle
            $0.presentedError = nil
        }

        await store.finish()

        let requests = editRequests.withValue { $0 }
        XCTAssertEqual(requests.count, 1)
        guard let envelope = requests.first?.createResponse else {
            XCTFail("Expected response envelope")
            return
        }
        XCTAssertNil(envelope.model)
        XCTAssertNil(envelope.params)
        XCTAssertNil(envelope.global_system_prompt)
    }

    func testLocalSubmitEditEditsAndStartsResponse() async {
        let conversationID = UUID()
        let messageID = UUID()
        let editRequestID = UUID()
        let responseRequestID = UUID()
        let responseID = UUID()
        let attachmentID = UUID()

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

        let editRequests = LockIsolated<[LocalMessageEditRequest]>([])
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let localFacet = LocalMessageFacetClient(
            ingest: { _ in },
            startResponse: { request in
                startRequests.withValue { $0.append(request) }
            },
            submit: { _ in },
            edit: { request in
                editRequests.withValue { $0.append(request) }
            },
            cancelActiveInference: { _ in },
            regenerateTitle: { _, _ in .started }
        )

        let uuidValues = LockIsolated([editRequestID, responseRequestID, responseID])
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                presentedError: "Old error",
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chatSettings = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = localFacet
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.submitEdit(text: "Edited locally", attachmentIDs: [attachmentID])) {
            $0.presentedError = nil
            $0.editSubmissionPhase = .validating
        }

        await store.receive(._editValidated(text: "Edited locally", attachmentIDs: [attachmentID], provider: provider, selection: selection)) {
            $0.editSubmissionPhase = .requestInFlight
        }
        await store.receive(._localEditAccepted) { $0.editingMessage = nil }

        await store.receive(._editRequestSucceeded) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .idle
            $0.presentedError = nil
        }

        await store.finish()

        for _ in 0..<10 where startRequests.withValue({ $0.isEmpty }) {
            await Task.yield()
        }

        let capturedEdits = editRequests.withValue { $0 }
        XCTAssertEqual(capturedEdits.count, 1)
        XCTAssertEqual(capturedEdits.first?.conversationID, conversationID)
        XCTAssertEqual(capturedEdits.first?.messageID, messageID)
        XCTAssertEqual(capturedEdits.first?.expectedProvider, provider)
        XCTAssertEqual(capturedEdits.first?.text, "Edited locally")
        XCTAssertEqual(capturedEdits.first?.attachmentIDs, [attachmentID])
        XCTAssertEqual(capturedEdits.first?.requestID, editRequestID)

        let capturedStarts = startRequests.withValue { $0 }
        XCTAssertEqual(capturedStarts.count, 1)
        XCTAssertEqual(capturedStarts.first?.conversationID, conversationID)
        XCTAssertEqual(capturedStarts.first?.replyTo, messageID)
        XCTAssertEqual(capturedStarts.first?.requestID, responseRequestID)
        XCTAssertEqual(capturedStarts.first?.responseID, responseID)
        XCTAssertEqual(capturedStarts.first?.promptMode, .text)
        XCTAssertEqual(capturedStarts.first?.model, selection.resourceID)
        XCTAssertEqual(capturedStarts.first?.expectedProvider, provider)
    }

    func testEditRequestFailsWhenProviderChanges() async {
        let conversationID = UUID()
        let messageID = UUID()
        let requestID = UUID()

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let changedProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-2",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: changedProvider.id,
            resourceID: "gpt-4",
            params: nil,
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { changedProvider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: changedProvider)
            }
        )

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            edit: { _ in
                XCTFail("Edit should not be invoked when provider changes")
            },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let uuidValues = LockIsolated([requestID])
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                presentedError: "Old error",
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.submitEdit(text: "Edited message", attachmentIDs: [])) {
            $0.presentedError = nil
            $0.editSubmissionPhase = .validating
        }

        let error = AppError.llmProviderUnavailable(capability: .llm)
        await store.receive(._editValidationFailed(error.userFacingMessage, appError: error)) {
            $0.editSubmissionPhase = .idle
            $0.presentedError = error.userFacingMessage
            $0.presentedAppError = error
        }

        await store.finish()
        XCTAssertEqual(store.state.editingMessage?.messageId, messageID)
    }

    func testLocalEditSessionUnavailableUsesAppErrorMessage() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "model",
            params: nil,
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let localFacet = LocalMessageFacetClient(
            ingest: { _ in },
            startResponse: { _ in throw AppError.inferenceSessionUnavailable(sessionState, capability: .llm) },
            submit: { _ in },
            edit: { _ in },
            cancelActiveInference: { _ in },
            regenerateTitle: { _, _ in .started }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = localFacet
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
        }

        await store.send(.submitEdit(text: "Edited locally", attachmentIDs: [])) {
            $0.presentedError = nil
            $0.editSubmissionPhase = .validating
        }

        await store.receive(._editValidated(text: "Edited locally", attachmentIDs: [], provider: provider, selection: selection)) {
            $0.editSubmissionPhase = .requestInFlight
        }
        await store.receive(._localEditAccepted) { $0.editingMessage = nil }

        let expected = AppError.inferenceSessionUnavailable(sessionState, capability: .llm).userFacingMessage
        await store.receive(._editRequestFailed(expected)) {
            $0.editSubmissionPhase = .idle
            $0.presentedError = expected
        }
    }

    func testLocalEditPreCommitFailureKeepsEditorOpenAndPreservesAppError() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Local",
            baseURL: "http://localhost",
            apiType: .completions
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "model",
            params: nil,
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let expectedError = AppError(code: .inference(.conversationBeingDeleted))
        let localFacet = LocalMessageFacetClient(
            ingest: { _ in },
            startResponse: { _ in XCTFail("Unexpected startResponse after failed edit") },
            submit: { _ in },
            edit: { _ in throw expectedError },
            cancelActiveInference: { _ in },
            regenerateTitle: { _, _ in .started }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                sessionState: sessionState,
                editingMessage: .init(conversationId: conversationID, messageId: messageID)
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = localFacet
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
        }

        await store.send(.submitEdit(text: "Edited locally", attachmentIDs: [])) {
            $0.presentedError = nil
            $0.editSubmissionPhase = .validating
        }

        await store.receive(._editValidated(text: "Edited locally", attachmentIDs: [], provider: provider, selection: selection)) {
            $0.editSubmissionPhase = .requestInFlight
        }

        await store.receive(._editValidationFailed(expectedError.userFacingMessage, appError: expectedError)) {
            $0.editSubmissionPhase = .idle
            $0.presentedError = expectedError.userFacingMessage
            $0.presentedAppError = expectedError
        }

        await store.finish()
        XCTAssertEqual(store.state.editingMessage?.messageId, messageID)
    }

    func testBeginEditIgnoredWhileEditRequestInFlight() async {
        let conversationID = UUID()
        let activeMessageID = UUID()
        let nextMessageID = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                editSubmissionPhase: .requestInFlight,
                editingMessage: .init(conversationId: conversationID, messageId: activeMessageID)
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(
            ChatConversationFeature.Action.beginEdit(
                messageId: nextMessageID,
                draftBackup: "backup",
                draft: "draft",
                attachmentIDs: []
            )
        )
        await store.finish()
        XCTAssertEqual(
            store.state.editingMessage,
            ChatConversationFeature.State.EditingMessage(
                conversationId: conversationID,
                messageId: activeMessageID
            )
        )
    }

    func testEditValidatedResetsPhaseWhenEditingTargetMissing() async {
        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: nil,
                editSubmissionPhase: .validating,
                editingMessage: nil
            )
        ) {
            ChatConversationFeature()
        }

        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Local", baseURL: "http://localhost")
        await store.send(._editValidated(text: "edited", attachmentIDs: [], provider: provider, selection: nil)) {
            $0.editSubmissionPhase = .idle
        }
    }

    func testEditValidatedUsesEditingTargetAfterConversationSwitch() async {
        let editingConversationID = UUID()
        let activeConversationID = UUID()
        let messageID = UUID()
        let requestID = UUID()
        let responseID = UUID()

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
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let editRequests = LockIsolated<[ServerBackedMessageEditRequest]>([])
        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            edit: { request in
                editRequests.withValue { $0.append(request) }
            },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let uuidValues = LockIsolated([requestID, responseID])
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: activeConversationID,
                sessionState: sessionState,
                editSubmissionPhase: .validating,
                editingMessage: .init(
                    conversationId: editingConversationID,
                    messageId: messageID
                )
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.promptTemplates = .testValue
            $0.tokenCounter = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(._editValidated(text: "Edited after switch", attachmentIDs: [], provider: provider, selection: selection)) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .requestInFlight
        }

        await store.receive(._editRequestSucceeded) {
            $0.editingMessage = nil
            $0.editSubmissionPhase = .idle
            $0.presentedError = nil
        }

        await store.finish()

        let requests = editRequests.withValue { $0 }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.conversationID, editingConversationID)
        XCTAssertEqual(requests.first?.messageID, messageID)
        XCTAssertEqual(requests.first?.text, "Edited after switch")
        XCTAssertEqual(requests.first?.requestID, requestID)
    }
}
