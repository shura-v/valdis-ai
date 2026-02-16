import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureEditTests: XCTestCase {
    func testIntakeCompletedAddsDraftAttachmentRefs() async {
        let attachmentID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 1_700_000_000) }
            $0.uuid = .incrementing
        }

        await store.send(
            ._intakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: attachmentID)],
                    skippedCount: 0
                )
            )
        ) {
            $0.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentID)]
            )
        }
    }

    func testIntakeCompletedUsesOriginDraftKey() async {
        let originConversationID = UUID()
        let activeConversationID = UUID()
        let attachmentID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(activeConversationId: activeConversationID)
        ) {
            ChatConversationFeature()
        }

        await store.send(
            ._intakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: attachmentID)],
                    skippedCount: 0,
                    draftKey: .existing(originConversationID)
                )
            )
        ) {
            $0.drafts[.existing(originConversationID)] = .init(
                text: "",
                attachments: [.init(id: attachmentID)]
            )
        }
    }

    func testGalleryIntakeRejectsInvalidImageData() async {
        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 1_700_000_000) }
            $0.uuid = .incrementing
        }

        await store.send(.ingestGalleryItems([.init(data: Data("not-an-image".utf8))], skippedCount: 0)) {
            $0.isAttachmentIntakeInFlight = true
        }

        await store.receive(
            ._intakeCompleted(
                .init(source: .gallery, added: [], skippedCount: 1)
            )
        ) {
            $0.isAttachmentIntakeInFlight = false
            $0.presentedError = "No valid photos were selected."
        }
    }

    func testGalleryLoadFailureWithoutPayloadShowsError() async {
        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        }

        await store.send(.ingestGalleryItems([], skippedCount: 3)) {
            $0.presentedError = "No valid photos were selected."
        }
    }

    func testGalleryIntakeIgnoredWhileAnotherIntakeInFlight() async {
        let store = TestStore(
            initialState: ChatConversationFeature.State(isAttachmentIntakeInFlight: true)
        ) {
            ChatConversationFeature()
        }

        await store.send(
            .ingestGalleryItems([.init(data: Data("x".utf8))], skippedCount: 0)
        )
    }

    func testGalleryIntakePartialFailureShowsSkippedWarning() async {
        let attachmentID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        }

        await store.send(
            ._intakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: attachmentID)],
                    skippedCount: 1
                )
            )
        ) {
            $0.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentID)]
            )
            $0.presentedError = "Some selected photos were skipped because they could not be processed."
        }
    }

    func testIntakeCompletedClearsStaleErrorAfterSuccessfulImport() async {
        let attachmentID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(presentedError: "No valid photos were selected.")
        ) {
            ChatConversationFeature()
        }

        await store.send(
            ._intakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: attachmentID)],
                    skippedCount: 0
                )
            )
        ) {
            $0.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentID)]
            )
            $0.presentedError = nil
        }
    }

    func testCancelEditWithoutRestoreCleansBackupAttachments() async {
        let conversationID = UUID()
        let attachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])
        var initialState = ChatConversationFeature.State(
            activeConversationId: conversationID,
            editingMessageId: UUID(),
            editingDraftBackup: "backup",
            drafts: [
                .existing(conversationID): .init(text: "editing", attachments: [])
            ],
            shouldRestoreDraftOnCancel: false
        )
        initialState.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: attachmentID)]
        )

        let store = TestStore(
            initialState: initialState
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.storageClient = StorageClient(
                draftAttachments: StorageDraftAttachmentsClient(
                    snapshot: { _ in nil },
                    snapshots: { _ in [] },
                    upsert: { _ in },
                    delete: { _ in },
                    deleteMany: { ids in
                        deletedIDs.withValue { $0 = ids }
                    }
                )
            )
        }

        store.exhaustivity = .off

        await store.send(.cancelEdit) {
            $0.editingMessageId = nil
            $0.editingDraftBackup = .empty
            $0.shouldRestoreDraftOnCancel = true
            $0.presentedError = nil
            $0.drafts = [:]
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [attachmentID])
    }

    func testFileIntakeShowsImagesOnlyErrorForNonImage() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("txt")
        try Data("hello".utf8).write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 1_700_000_000) }
            $0.uuid = .incrementing
        }

        await store.send(.ingestFileURLs([tempURL])) {
            $0.isAttachmentIntakeInFlight = true
        }

        await store.receive(
            ._intakeCompleted(
                .init(source: .fileImporter, added: [], skippedCount: 1)
            )
        ) {
            $0.isAttachmentIntakeInFlight = false
            $0.presentedError = "No valid images were selected. Only image files are supported."
        }
    }

    func testDraftAttachmentActionsMutateCurrentDraft() async {
        let attachmentA = UUID()
        let attachmentB = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State()
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.storageClient = .testNoop
        }

        await store.send(
            .addDraftAttachments([
                .init(id: attachmentA),
                .init(id: attachmentB),
            ])
        ) {
            $0.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentA), .init(id: attachmentB)]
            )
        }

        await store.send(.removeDraftAttachment(attachmentA)) {
            $0.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentB)]
            )
        }

        await store.send(.clearDraftAttachments) {
            $0.drafts = [:]
        }
    }

    func testBeginEditAndCancelRestoresAttachmentBackup() async {
        let messageID = UUID()
        let attachmentID = UUID()
        let existingConversationID = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: existingConversationID,
                drafts: [
                    .existing(existingConversationID): .init(
                        text: "before",
                        attachments: [.init(id: attachmentID)]
                    )
                ]
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(
            .beginEdit(
                messageId: messageID,
                draftBackup: "before",
                draft: "editing"
            )
        ) {
            $0.editingMessageId = messageID
            $0.editingDraftBackup = .init(
                text: "before",
                attachments: [.init(id: attachmentID)]
            )
            $0.presentedError = nil
            $0.drafts[.existing(existingConversationID)] = .init(
                text: "editing",
                attachments: []
            )
        }

        await store.send(.cancelEdit) {
            $0.editingMessageId = nil
            $0.editingDraftBackup = .empty
            $0.shouldRestoreDraftOnCancel = true
            $0.presentedError = nil
            $0.drafts[.existing(existingConversationID)] = .init(
                text: "before",
                attachments: [.init(id: attachmentID)]
            )
        }
    }

    func testSetActiveConversationNilCancelsEditAndCleansEditingAttachments() async {
        let conversationID = UUID()
        let editingAttachmentID = UUID()
        let backupAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])
        var initialState = ChatConversationFeature.State(
            activeConversationId: conversationID,
            editingMessageId: UUID(),
            drafts: [
                .existing(conversationID): .init(
                    text: "editing",
                    attachments: [.init(id: editingAttachmentID)]
                )
            ]
        )
        initialState.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: backupAttachmentID)]
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.storageClient = StorageClient(
                draftAttachments: StorageDraftAttachmentsClient(
                    snapshot: { _ in nil },
                    snapshots: { _ in [] },
                    upsert: { _ in },
                    delete: { _ in },
                    deleteMany: { ids in
                        deletedIDs.withValue { $0 = ids }
                    }
                )
            )
        }

        store.exhaustivity = .off

        await store.send(.setActiveConversation(nil)) {
            $0.activeConversationId = nil
            $0.isSending = false
            $0.pendingSentMessageId = nil
            $0.sendValidationState = .idle
            $0.editingMessageId = nil
            $0.editingDraftBackup = .empty
            $0.isSessionConnected = false
            $0.presentedError = nil
            $0.isFlushInFlight = false
            $0.historyPhase = .idle
            $0.connectionState = .idle
            $0.drafts[.existing(conversationID)] = .init(
                text: "backup",
                attachments: [.init(id: backupAttachmentID)]
            )
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [editingAttachmentID])
    }

    func testServerBackedSubmitEditSendsRequestAndCancelsEditing() async {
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
            submit: { request in
                ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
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
                editingMessageId: messageID,
                editingDraftBackup: "draft"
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

        await store.send(.submitEdit("  Edited message  ")) {
            $0.presentedError = nil
            $0.shouldRestoreDraftOnCancel = false
        }

        await store.receive(._editValidated("Edited message"))

        await store.receive(.cancelEdit) {
            $0.editingMessageId = nil
            $0.editingDraftBackup = .empty
            $0.presentedError = nil
            $0.shouldRestoreDraftOnCancel = true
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
        XCTAssertEqual(request.requestID, requestID)

        guard let envelope = request.createResponse else {
            XCTFail("Expected response envelope")
            return
        }
        XCTAssertEqual(envelope.reply_to, messageID)
        XCTAssertEqual(envelope.model, selection.resourceID)
        XCTAssertEqual(envelope.prompt_mode, .text)
        XCTAssertEqual(envelope.response_id, responseID)
    }

    func testLocalSubmitEditEditsAndStartsResponse() async {
        let conversationID = UUID()
        let messageID = UUID()
        let editRequestID = UUID()
        let responseRequestID = UUID()
        let responseID = UUID()

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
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
                editingMessageId: messageID,
                editingDraftBackup: "draft"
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

        await store.send(.submitEdit("Edited locally")) {
            $0.presentedError = nil
            $0.shouldRestoreDraftOnCancel = false
        }

        await store.receive(._editValidated("Edited locally"))

        await store.receive(.cancelEdit) {
            $0.editingMessageId = nil
            $0.editingDraftBackup = .empty
            $0.presentedError = nil
            $0.shouldRestoreDraftOnCancel = true
        }

        await store.finish()

        for _ in 0..<10 where startRequests.withValue({ $0.isEmpty }) {
            await Task.yield()
        }

        let capturedEdits = editRequests.withValue { $0 }
        XCTAssertEqual(capturedEdits.count, 1)
        XCTAssertEqual(capturedEdits.first?.conversationID, conversationID)
        XCTAssertEqual(capturedEdits.first?.messageID, messageID)
        XCTAssertEqual(capturedEdits.first?.text, "Edited locally")
        XCTAssertEqual(capturedEdits.first?.requestID, editRequestID)

        let capturedStarts = startRequests.withValue { $0 }
        XCTAssertEqual(capturedStarts.count, 1)
        XCTAssertEqual(capturedStarts.first?.conversationID, conversationID)
        XCTAssertEqual(capturedStarts.first?.replyTo, messageID)
        XCTAssertEqual(capturedStarts.first?.requestID, responseRequestID)
        XCTAssertEqual(capturedStarts.first?.responseID, responseID)
        XCTAssertEqual(capturedStarts.first?.promptMode, .text)
        XCTAssertEqual(capturedStarts.first?.model, selection.resourceID)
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
            submit: { request in
                ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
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
                editingMessageId: messageID,
                editingDraftBackup: "draft"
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

        await store.send(.submitEdit("Edited message")) {
            $0.presentedError = nil
            $0.shouldRestoreDraftOnCancel = false
        }

        await store.receive(._editValidated("Edited message"))

        await store.receive(._editRequestFailed("Provider changed")) {
            $0.presentedError = "Provider changed"
        }

        await store.finish()

        XCTAssertEqual(store.state.editingMessageId, messageID)
        XCTAssertEqual(store.state.editingDraftBackup, .init(text: "draft"))
        XCTAssertFalse(store.state.shouldRestoreDraftOnCancel)
    }
}
