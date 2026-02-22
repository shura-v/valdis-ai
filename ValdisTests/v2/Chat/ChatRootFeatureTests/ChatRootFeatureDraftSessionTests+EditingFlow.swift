import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
extension ChatRootFeatureDraftSessionTests {
    func testEditValidatedRunsCleanupAndRestoresBackupDraft() async {
        let conversationID = UUID()
        let messageID = UUID()
        let backupAttachmentID = UUID()
        let removedAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editingMessage = .init(
            conversationId: conversationID,
            messageId: messageID
        )
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "editing",
            attachments: [.init(id: backupAttachmentID)],
            initialAttachments: [backupAttachmentID],
            markedDeleted: [removedAttachmentID]
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [backupAttachmentID]))) {
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "backup",
                attachments: [.init(id: backupAttachmentID)]
            )
        }
        await store.finish()

        XCTAssertEqual(
            deletedIDs.withValue { $0 }.sorted { $0.uuidString < $1.uuidString },
            [removedAttachmentID].sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(conversationID)],
            .init(text: "backup", attachments: [.init(id: backupAttachmentID)])
        )
    }

    func testEditValidatedUsesEditingConversationDraftWhenActiveConversationChanged() async {
        let editingConversationID = UUID()
        let activeConversationID = UUID()
        let messageID = UUID()
        let editAttachmentID = UUID()
        let activeAttachmentID = UUID()
        let removedFromEditID = UUID()
        let removedFromActiveID = UUID()
        let backupAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = activeConversationID
        initialState.conversation.editingMessage = .init(
            conversationId: editingConversationID,
            messageId: messageID
        )
        initialState.draftSession.activeConversationId = activeConversationID
        initialState.draftSession.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(editingConversationID)] = .init(
            text: "editing",
            attachments: [.init(id: editAttachmentID)],
            initialAttachments: [editAttachmentID],
            markedDeleted: [removedFromEditID]
        )
        initialState.draftSession.drafts[.existing(activeConversationID)] = .init(
            text: "active",
            attachments: [.init(id: activeAttachmentID)],
            markedDeleted: [removedFromActiveID]
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [editAttachmentID])))
        await store.finish()

        XCTAssertEqual(deletedIDs.withValue { $0 }, [removedFromEditID])
        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(editingConversationID)],
            .init(text: "backup", attachments: [.init(id: backupAttachmentID)])
        )
        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(activeConversationID)],
            .init(
                text: "active",
                attachments: [.init(id: activeAttachmentID)],
                markedDeleted: [removedFromActiveID]
            )
        )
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
            .conversation(
                .beginEdit(
                    messageId: messageID,
                    draftBackup: "before",
                    draft: "editing",
                    attachmentIDs: []
                )
            )
        ) {
            $0.conversation.editingMessage = .init(
                conversationId: conversationID,
                messageId: messageID
            )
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
            $0.conversation.editingMessage = nil
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "before",
                attachments: [.init(id: attachmentID)]
            )
        }
    }

    func testBeginEditWhileEditingSameConversationSwitchesTargetAndKeepsBackupDraft() async {
        let conversationID = UUID()
        let oldMessageID = UUID()
        let newMessageID = UUID()
        let backupAttachmentID = UUID()
        let oldEditAttachmentID = UUID()
        let initialEditedAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editingMessage = .init(
            conversationId: conversationID,
            messageId: oldMessageID
        )
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.editingDraftBackup = .init(
            text: "before",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "editing old",
            attachments: [.init(id: oldEditAttachmentID)],
            initialAttachments: [initialEditedAttachmentID]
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

        await store.send(
            .conversation(
                .beginEdit(
                    messageId: newMessageID,
                    draftBackup: "ignored",
                    draft: "editing new",
                    attachmentIDs: []
                )
            )
        ) {
            $0.conversation.editingMessage = .init(
                conversationId: conversationID,
                messageId: newMessageID
            )
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .init(
                text: "before",
                attachments: [.init(id: backupAttachmentID)]
            )
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "editing new",
                attachments: []
            )
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [oldEditAttachmentID])
    }

    func testBeginEditInAnotherConversationRestoresPreviousConversationDraft() async {
        let conversationA = UUID()
        let messageA = UUID()
        let conversationB = UUID()
        let messageB = UUID()
        let draftAttachmentA = UUID()
        let editAttachmentA = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationB
        initialState.conversation.editingMessage = .init(
            conversationId: conversationA,
            messageId: messageA
        )
        initialState.draftSession.activeConversationId = conversationB
        initialState.draftSession.editingDraftBackup = .init(
            text: "draft a",
            attachments: [.init(id: draftAttachmentA)]
        )
        initialState.draftSession.drafts[.existing(conversationA)] = .init(
            text: "editing a",
            attachments: [.init(id: editAttachmentA)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            .conversation(
                .beginEdit(
                    messageId: messageB,
                    draftBackup: "",
                    draft: "editing b",
                    attachmentIDs: []
                )
            )
        ) {
            $0.conversation.editingMessage = .init(
                conversationId: conversationB,
                messageId: messageB
            )
            $0.conversation.presentedError = nil
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.editingDraftBackup = .init(
                text: "",
                attachments: []
            )
            $0.draftSession.drafts[.existing(conversationA)] = .init(
                text: "draft a",
                attachments: [.init(id: draftAttachmentA)]
            )
            $0.draftSession.drafts[.existing(conversationB)] = .init(
                text: "editing b",
                attachments: []
            )
        }
    }

    func testAttachmentIntakeCompletionUpdatesDraftSessionAndShowsAlert() async {
        let attachmentID = UUID()
        let jobID = UUID()
        let presentedAlerts = LockIsolated<[AlertDescriptor]>([])
        var initialState = ChatRootFeature.State()
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )
        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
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
                    deleteMany: { _ in }
                )
            )
            $0.alertClient = AlertClient(
                present: { descriptor in
                    presentedAlerts.withValue { $0.append(descriptor) }
                },
                dismiss: {}
            )
            $0.textToSpeech = .test()
        }
        store.exhaustivity = .off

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
        }

        await store.finish()

        let alerts = presentedAlerts.withValue { $0 }
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.title, "Some selected photos were skipped because they could not be processed.")
        XCTAssertEqual(alerts.first?.message, "Try selecting different photos and try again.")
    }


    func testBeginEditDoesNotMutateDraftWhenEditSubmissionInFlight() async {
        let conversationID = UUID()
        let currentAttachmentID = UUID()
        let initialAttachmentID = UUID()
        let markedDeletedID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editSubmissionPhase = .requestInFlight
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "current",
            attachments: [.init(id: currentAttachmentID)],
            initialAttachments: [initialAttachmentID],
            markedDeleted: [markedDeletedID]
        )
        initialState.draftSession.editingDraftBackup = .init(text: "backup")

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            .conversation(
                .beginEdit(
                    messageId: UUID(),
                    draftBackup: "backup",
                    draft: "edit",
                    attachmentIDs: []
                )
            )
        )

        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(conversationID)],
            .init(
                text: "current",
                attachments: [.init(id: currentAttachmentID)],
                initialAttachments: [initialAttachmentID],
                markedDeleted: [markedDeletedID]
            )
        )
        XCTAssertEqual(store.state.draftSession.editingDraftBackup.text, "backup")
    }

    func testCancelEditUsesEditingConversationDraftKeyAfterConversationSwitch() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let messageA = UUID()
        let backupAttachmentA = UUID()
        let newAttachmentA = UUID()
        let deletedAttachmentA = UUID()
        let initialAttachmentA = UUID()
        let attachmentB = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationB
        initialState.conversation.editingMessage = .init(
            conversationId: conversationA,
            messageId: messageA
        )
        initialState.draftSession.activeConversationId = conversationB
        initialState.draftSession.shouldRestoreDraftOnCancel = true
        initialState.draftSession.editingDraftBackup = .init(
            text: "backup a",
            attachments: [.init(id: backupAttachmentA)]
        )
        initialState.draftSession.drafts[.existing(conversationA)] = .init(
            text: "editing a",
            attachments: [.init(id: newAttachmentA)],
            initialAttachments: [initialAttachmentA],
            markedDeleted: [deletedAttachmentA]
        )
        initialState.draftSession.drafts[.existing(conversationB)] = .init(
            text: "draft b",
            attachments: [.init(id: attachmentB)]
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

        await store.send(.conversation(.cancelEdit)) {
            $0.conversation.editingMessage = nil
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationA)] = .init(
                text: "backup a",
                attachments: [.init(id: backupAttachmentA)]
            )
            $0.draftSession.drafts[.existing(conversationB)] = .init(
                text: "draft b",
                attachments: [.init(id: attachmentB)]
            )
        }

        await store.finish()
        XCTAssertEqual(
            deletedIDs.withValue { $0 },
            [deletedAttachmentA, newAttachmentA]
                .sorted { $0.uuidString < $1.uuidString }
        )
    }

    func testCancelEditDeletesOnlyEditAddedAttachments() async {
        let conversationID = UUID()
        let messageID = UUID()
        let initialKeptID = UUID()
        let initialRemovedID = UUID()
        let addedCurrentID = UUID()
        let addedThenRemovedID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editingMessage = .init(
            conversationId: conversationID,
            messageId: messageID
        )
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.shouldRestoreDraftOnCancel = true
        initialState.draftSession.editingDraftBackup = .init(text: "restored")
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "editing",
            attachments: [.init(id: initialKeptID), .init(id: addedCurrentID)],
            initialAttachments: [initialKeptID, initialRemovedID],
            markedDeleted: [initialRemovedID, addedThenRemovedID]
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

        await store.send(.conversation(.cancelEdit)) {
            $0.conversation.editingMessage = nil
            $0.conversation.presentedError = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(conversationID)] = .init(text: "restored")
        }

        await store.finish()
        XCTAssertEqual(
            deletedIDs.withValue { $0 },
            [addedCurrentID, addedThenRemovedID].sorted { $0.uuidString < $1.uuidString }
        )
    }

    func testEditRequestSucceededDoesNotRunExtraCleanup() async {
        let conversationID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.draftSession.activeConversationId = conversationID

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

        await store.send(.conversation(._editRequestSucceeded)) {
            $0.conversation.presentedError = nil
            $0.draftSession.shouldRestoreDraftOnCancel = true
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [])
    }

    func testEditValidatedCleanupUsesSnapshotAndIgnoresLaterDraftChanges() async {
        let conversationID = UUID()
        let messageID = UUID()
        let sentAttachmentID = UUID()
        let removedBeforeSubmitID = UUID()
        let backupAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editingMessage = .init(
            conversationId: conversationID,
            messageId: messageID
        )
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "editing",
            attachments: [.init(id: sentAttachmentID)],
            initialAttachments: [sentAttachmentID],
            markedDeleted: [removedBeforeSubmitID]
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [sentAttachmentID]))) {
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "backup",
                attachments: [.init(id: backupAttachmentID)]
            )
        }

        await store.send(.conversation(.removeAttachment(backupAttachmentID))) {
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "backup",
                attachments: [],
                markedDeleted: [backupAttachmentID]
            )
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [removedBeforeSubmitID])
    }

    func testAttachmentIntakeCompletionAfterConversationSwitchAppliesToInitiatingDraftKey() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let attachmentA = UUID()
        let attachmentB = UUID()
        let intakeAttachmentID = UUID()
        let jobID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationB
        initialState.draftSession.activeConversationId = conversationB
        initialState.draftSession.drafts[.existing(conversationA)] = .init(
            text: "draft a",
            attachments: [.init(id: attachmentA)]
        )
        initialState.draftSession.drafts[.existing(conversationB)] = .init(
            text: "draft b",
            attachments: [.init(id: attachmentB)]
        )
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.existing(conversationA)),
            conversationIdAtStart: conversationA,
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
                    jobId: jobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[jobID] = nil
            $0.draftSession.drafts[.existing(conversationA)] = .init(
                text: "draft a",
                attachments: [.init(id: attachmentA), .init(id: intakeAttachmentID)]
            )
            $0.draftSession.drafts[.existing(conversationB)] = .init(
                text: "draft b",
                attachments: [.init(id: attachmentB)]
            )
            $0.conversation.presentedError = nil
        }
    }

}
