import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureDraftSessionTests: XCTestCase {
    func testConversationDraftActionsMutateRootDraftSession() async {
        let attachmentA = UUID()
        let attachmentB = UUID()

        let store = makeChatRootFeatureTestStore(initialState: ChatRootFeature.State())

        await store.send(.conversation(.addAttachments([.init(id: attachmentA), .init(id: attachmentB)]))) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentA), .init(id: attachmentB)]
            )
        }

        await store.send(.conversation(.updateDraft("hello"))) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "hello",
                attachments: [.init(id: attachmentA), .init(id: attachmentB)]
            )
        }
    }

    func testRemoveAndClearAttachmentsTriggerCleanup() async {
        let attachmentA = UUID()
        let attachmentB = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: [.init(id: attachmentA), .init(id: attachmentB)]
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages = .testValue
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
            $0.textToSpeech = .test()
        }
        store.exhaustivity = .off

        await store.send(.conversation(.removeAttachment(attachmentA))) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentB)]
            )
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [attachmentA])
    }

    func testBeginEditAndCancelRestoresDraftFromBackup() async {
        let conversationID = UUID()
        let messageID = UUID()
        let attachmentID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "before",
            attachments: [.init(id: attachmentID)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            .conversation(.beginEdit(messageId: messageID, draftBackup: "before", draft: "editing"))
        ) {
            $0.conversation.editingMessageId = messageID
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .init(
                text: "before",
                attachments: [.init(id: attachmentID)]
            )
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "editing",
                attachments: []
            )
        }

        await store.send(.conversation(.cancelEdit)) {
            $0.conversation.editingMessageId = nil
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "before",
                attachments: [.init(id: attachmentID)]
            )
        }
    }

    func testAttachmentIntakeCompletionUpdatesDraftSessionAndError() async {
        let attachmentID = UUID()
        let jobID = UUID()
        var initialState = ChatRootFeature.State()
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )
        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: attachmentID)],
                    skippedCount: 1,
                    jobId: jobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[jobID] = nil
            $0.draftSession.drafts[.newConversation] = .init(
                text: "",
                attachments: [.init(id: attachmentID)]
            )
            $0.conversation.presentedError = "Some selected photos were skipped because they could not be processed."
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
            $0.conversation.presentedError = "Endpoint is not configured. Add a Base URL and try again."
            $0.draftSession.shouldClearNewDraftOnAccept = false
        }

        XCTAssertEqual(
            store.state.draftSession.drafts[.newConversation],
            .init(text: "hello", attachments: [.init(id: attachmentID)])
        )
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

    func testSetActiveConversationDuringEditCleansTemporaryAttachments() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let messageID = UUID()
        let backupAttachmentID = UUID()
        let editAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationA
        initialState.draftSession.activeConversationId = conversationA
        initialState.conversation.editingMessageId = messageID
        initialState.draftSession.editingDraftBackup = .init(
            text: "before",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(conversationA)] = .init(
            text: "editing",
            attachments: [.init(id: editAttachmentID)]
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
            $0.conversation.editingMessageId = nil
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationA)] = nil
            $0.wasStreaming = false
        }

        await store.finish()

        XCTAssertEqual(
            deletedIDs.withValue { $0 },
            [backupAttachmentID, editAttachmentID].sorted { $0.uuidString < $1.uuidString }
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

        await store.send(.conversation(._serverSubmissionFinished(conversationID, [messageA, messageB]))) {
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
            source: .gallery,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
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
}
