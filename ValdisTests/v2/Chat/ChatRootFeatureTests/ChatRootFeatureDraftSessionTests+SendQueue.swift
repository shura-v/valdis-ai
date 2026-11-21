import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
extension ChatRootFeatureDraftSessionTests {
    func testAttachmentOnlySendStartsValidation() async {
        let attachmentID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .idle,
            failure: nil
        )
        var initialState = ChatRootFeature.State()
        initialState.conversation.sessionState = sessionState
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: [.init(id: attachmentID)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            .conversation(.sendText("", attachmentIDs: [attachmentID]))
        ) {
            $0.conversation.sendValidationState = .validating
            $0.draftSession.shouldClearNewDraftOnAccept = true
        }

        await store.receive(
            .conversation(._sendTextValidationFailed("Endpoint is not configured. Add a Base URL and try again."))
        ) {
            $0.conversation.sendValidationState = .rejected
            $0.conversation.pendingSendAttachmentIDs = []
            $0.conversation.presentedError = "Endpoint is not configured. Add a Base URL and try again."
            $0.draftSession.shouldClearNewDraftOnAccept = false
        }
    }

    func testRejectedSendDoesNotClearDraftOrAttachments() async {
        let attachmentID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .idle,
            failure: nil
        )
        var initialState = ChatRootFeature.State()
        initialState.conversation.sessionState = sessionState
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "hello",
            attachments: [.init(id: attachmentID)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.conversation(.sendText("hello"))) {
            $0.conversation.sendValidationState = .validating
            $0.draftSession.shouldClearNewDraftOnAccept = true
        }

        await store.receive(
            .conversation(._sendTextValidationFailed("Endpoint is not configured. Add a Base URL and try again."))
        ) {
            $0.conversation.sendValidationState = .rejected
            $0.conversation.pendingSendAttachmentIDs = []
            $0.conversation.presentedError = "Endpoint is not configured. Add a Base URL and try again."
            $0.draftSession.shouldClearNewDraftOnAccept = false
        }

        XCTAssertEqual(
            store.state.draftSession.drafts[.newConversation],
            .init(text: "hello", attachments: [.init(id: attachmentID)])
        )
    }

    func testSendDuringProviderSwitchPreservesDraftAndAttachments() async {
        let a = ProviderSnapshot(id: UUID(), capability: .llm, kind: .serverBacked, label: "A", baseURL: "wss://example.test")
        let b = RoleSelectionSnapshot<LLMParams>(instanceId: UUID(), resourceID: "model-b", params: nil, updatedAt: .now)
        let attachmentID = UUID()
        let draft = ComposerDraft(text: "  Keep my draft  ", attachments: [.init(id: attachmentID)])
        let error = AppError.llmProviderUnavailable(capability: .llm)

        for conversationID: UUID? in [nil, UUID()] {
            let key = conversationID.map(ChatDraftKey.existing) ?? .newConversation
            var initial = ChatRootFeature.State()
            initial.conversation.sessionState = SessionState(capability: .llm, provider: a, phase: .disconnecting, failure: nil)
            initial.conversation.activeConversationId = conversationID
            initial.draftSession.activeConversationId = conversationID
            initial.draftSession.drafts[key] = draft
            let store = makeChatRootFeatureTestStore(initialState: initial)
            // New chat: already switching. Existing chat: switch starts during validation.
            let stillOnA = LockIsolated(conversationID != nil)
            store.dependencies.chatSelection.llmContext = {
                if stillOnA.withValue({ onA in defer { onA = false }; return onA }) {
                    return LlmSelectionContext(selection: nil, provider: a)
                }
                return LlmSelectionContext(selection: b, provider: nil)
            }
            await store.send(.conversation(.sendText(draft.text, attachmentIDs: [attachmentID]))) {
                $0.conversation.sendValidationState = .validating
                $0.draftSession.shouldClearNewDraftOnAccept = conversationID == nil
            }
            await store.receive(.conversation(._sendTextValidationFailed(error.userFacingMessage, appError: error))) {
                $0.conversation.sendValidationState = .rejected
                $0.conversation.presentedError = error.userFacingMessage
                $0.conversation.presentedAppError = error
                $0.draftSession.shouldClearNewDraftOnAccept = false
            }
            await store.finish()
            XCTAssertEqual(store.state.draftSession.drafts[key], draft)
            XCTAssertTrue(store.state.draftSession.sendWorkQueue.isEmpty)
            XCTAssertEqual(store.state.conversation.activeConversationId, conversationID)
        }
    }

    func testValidatedSendClearsDraftImmediately() async {
        let attachmentID = UUID()
        var draftSession = ChatRootFeature.DraftSessionFeature.State()
        draftSession.drafts[.newConversation] = .init(
            text: "hello",
            attachments: [.init(id: attachmentID)]
        )
        draftSession.shouldClearNewDraftOnAccept = true
        let sendRequestID = UUID()

        draftSession.stagePendingSendCleanupForCurrentDraft(
            sendRequestId: sendRequestID,
            reboundIntakeJobIDs: []
        )

        XCTAssertEqual(
            draftSession.sendWorkQueue,
            [
                .init(
                    id: sendRequestID,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentID],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: true,
                    phase: .readyToSubmit
                )
            ]
        )
        XCTAssertEqual(draftSession.drafts, [:])
        XCTAssertFalse(draftSession.shouldClearNewDraftOnAccept)
    }

    func testSetActiveConversationDuringEditKeepsEditContext() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let messageID = UUID()
        let backupAttachmentID = UUID()
        let editAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationA
        initialState.draftSession.activeConversationId = conversationA
        initialState.conversation.editingMessage = .init(
            conversationId: conversationA,
            messageId: messageID
        )
        initialState.draftSession.editingDraftBackup = .init(
            text: "before",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(conversationA)] = .init(
            text: "editing",
            attachments: [.init(id: editAttachmentID)],
            initialAttachments: [backupAttachmentID]
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages = .testValue
            $0.textToSpeech = .test()
            $0.storageClient = StorageClient(
                attachments: StorageAttachmentsClient(
                    snapshot: { _ in nil },
                    snapshots: { _ in [] },
                    upsert: { _ in },
                    delete: { _ in },
                    deleteMany: { ids in
                        deletedIDs.withValue { $0 = ids.sorted { $0.uuidString < $1.uuidString } }
                    }
                )
            )
        }
        store.exhaustivity = .off

        await store.send(.conversation(.setActiveConversation(conversationB))) {
            $0.wasStreaming = false
        }

        await store.finish()

        XCTAssertEqual(deletedIDs.withValue { $0 }, [])
        XCTAssertEqual(
            store.state.conversation.editingMessage,
            .init(conversationId: conversationA, messageId: messageID)
        )
        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(conversationA)],
            .init(
                text: "editing",
                attachments: [.init(id: editAttachmentID)],
                initialAttachments: [backupAttachmentID]
            )
        )
    }

    func testSessionErrorDoesNotDropQueuedAttachments() async {
        let attachmentA = UUID()
        let attachmentB = UUID()
        let sendRequestA = UUID()
        let sendRequestB = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestA,
                draftKey: .newConversation,
                attachmentIDs: [attachmentA],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            ),
            .init(
                id: sendRequestB,
                draftKey: .newConversation,
                attachmentIDs: [attachmentB],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            )
        ]

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages = .testValue
            $0.textToSpeech = .test()
            $0.storageClient = StorageClient(
                attachments: StorageAttachmentsClient(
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

        await store.send(.conversation(.sessionEvent(.error(.init(message: "Stage failed")))))

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [])
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.count, 2)
    }

    func testServerSubmissionFinishedConsumesQueueWithoutDeletingAttachments() async {
        let conversationID = UUID()
        let sendRequestA = UUID()
        let sendRequestB = UUID()
        let attachmentA = UUID()
        let attachmentB = UUID()
        let messageA = UUID()
        let messageB = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestA,
                draftKey: .newConversation,
                attachmentIDs: [attachmentA],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            ),
            .init(
                id: sendRequestB,
                draftKey: .newConversation,
                attachmentIDs: [attachmentB],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            )
        ]

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages = .testValue
            $0.textToSpeech = .test()
            $0.storageClient = StorageClient(
                attachments: StorageAttachmentsClient(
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

        await store.send(.conversation(._localSubmissionFinished(conversationID, [messageA, messageB]))) {
            $0.draftSession.sendWorkQueue = []
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [])
    }

    func testIntakeCompletionReboundToSendOwnerAppendsPendingCleanup() async {
        let existingAttachmentID = UUID()
        let intakeAttachmentID = UUID()
        let sendRequestID = UUID()
        let intakeJobID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestID,
                draftKey: .newConversation,
                attachmentIDs: [existingAttachmentID],
                reboundIntakeJobIDs: [intakeJobID],
                shouldClearNewDraftOnAccept: false,
                phase: .collecting
            )
        ]
        initialState.attachmentIntake.jobs[intakeJobID] = .init(
            owner: .sendOwner(sendRequestID),
            conversationIdAtStart: nil,
            phase: .running,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    added: [.init(id: intakeAttachmentID)],
                    skippedCount: 0,
                    jobId: intakeJobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeJobID] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendRequestID,
                    draftKey: .newConversation,
                    attachmentIDs: [existingAttachmentID, intakeAttachmentID],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
            $0.conversation.presentedError = nil
        }
    }

    func testIntakeFailureReboundToSendOwnerKeepsQueuedAttachmentsAndMarksReady() async {
        let existingAttachmentID = UUID()
        let sendRequestID = UUID()
        let intakeJobID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.presentedError = "existing error"
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestID,
                draftKey: .newConversation,
                attachmentIDs: [existingAttachmentID],
                reboundIntakeJobIDs: [intakeJobID],
                shouldClearNewDraftOnAccept: false,
                phase: .collecting
            )
        ]
        initialState.attachmentIntake.jobs[intakeJobID] = .init(
            owner: .sendOwner(sendRequestID),
            conversationIdAtStart: nil,
            phase: .running,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    added: [],
                    skippedCount: 1,
                    jobId: intakeJobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeJobID] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendRequestID,
                    draftKey: .newConversation,
                    attachmentIDs: [existingAttachmentID],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
            $0.conversation.presentedError = "existing error"
        }
    }

    func testMultipleSendWorkItemsProcessReboundJobsWithoutCrossMutation() async {
        let sendRequestA = UUID()
        let sendRequestB = UUID()
        let attachmentA0 = UUID()
        let attachmentB0 = UUID()
        let attachmentA1 = UUID()
        let attachmentA2 = UUID()
        let intakeA1 = UUID()
        let intakeA2 = UUID()
        let intakeB1 = UUID()

        var initialState = ChatRootFeature.State()
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestA,
                draftKey: .newConversation,
                attachmentIDs: [attachmentA0],
                reboundIntakeJobIDs: [intakeA1, intakeA2],
                shouldClearNewDraftOnAccept: false,
                phase: .collecting
            ),
            .init(
                id: sendRequestB,
                draftKey: .newConversation,
                attachmentIDs: [attachmentB0],
                reboundIntakeJobIDs: [intakeB1],
                shouldClearNewDraftOnAccept: false,
                phase: .collecting
            )
        ]
        initialState.attachmentIntake.jobs[intakeA1] = .init(
            owner: .sendOwner(sendRequestA),
            conversationIdAtStart: nil,
            phase: .running,
            error: ""
        )
        initialState.attachmentIntake.jobs[intakeA2] = .init(
            owner: .sendOwner(sendRequestA),
            conversationIdAtStart: nil,
            phase: .running,
            error: ""
        )
        initialState.attachmentIntake.jobs[intakeB1] = .init(
            owner: .sendOwner(sendRequestB),
            conversationIdAtStart: nil,
            phase: .running,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    added: [.init(id: attachmentA1)],
                    skippedCount: 0,
                    jobId: intakeA1
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeA1] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendRequestA,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentA0, attachmentA1],
                    reboundIntakeJobIDs: [intakeA2],
                    shouldClearNewDraftOnAccept: false,
                    phase: .collecting
                ),
                .init(
                    id: sendRequestB,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentB0],
                    reboundIntakeJobIDs: [intakeB1],
                    shouldClearNewDraftOnAccept: false,
                    phase: .collecting
                )
            ]
            $0.conversation.presentedError = nil
        }

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    added: [],
                    skippedCount: 1,
                    jobId: intakeB1
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeB1] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendRequestA,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentA0, attachmentA1],
                    reboundIntakeJobIDs: [intakeA2],
                    shouldClearNewDraftOnAccept: false,
                    phase: .collecting
                ),
                .init(
                    id: sendRequestB,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentB0],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
        }

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    added: [.init(id: attachmentA2)],
                    skippedCount: 0,
                    jobId: intakeA2
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeA2] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendRequestA,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentA0, attachmentA1, attachmentA2],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                ),
                .init(
                    id: sendRequestB,
                    draftKey: .newConversation,
                    attachmentIDs: [attachmentB0],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
            $0.conversation.presentedError = nil
        }
    }

    func testHistorySyncFailureDoesNotConsumeQueuedSendCleanup() async {
        let conversationID = UUID()
        let sendRequestID = UUID()
        let attachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendRequestID,
                draftKey: .existing(conversationID),
                attachmentIDs: [attachmentID],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            )
        ]

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages = .testValue
            $0.textToSpeech = .test()
            $0.storageClient = StorageClient(
                attachments: StorageAttachmentsClient(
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

        await store.send(
            .conversation(
                ._historySyncFinished(
                    conversationID,
                    .failed(.init(message: "sync failed"))
                )
            )
        )

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [])
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.count, 1)
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.first?.attachmentIDs, [attachmentID])
    }

}
