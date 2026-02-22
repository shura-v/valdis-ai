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

    func testDraftAttachmentCountIsClampedToTen() async {
        let existing = (0..<9).map { _ in UUID() }
        let addedA = UUID()
        let addedB = UUID()

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: existing.map { .init(id: $0) }
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.conversation(.addAttachments([.init(id: addedA), .init(id: addedB)]))) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "",
                attachments: existing.map { .init(id: $0) } + [.init(id: addedA)]
            )
        }
    }

    func testDraftAttachmentClampShowsAppErrorAlert() async {
        let existing = (0..<ComposerDraft.maxAttachmentCount).map { _ in UUID() }
        let overflow = UUID()
        let presentedAlerts = LockIsolated<[AlertDescriptor]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: existing.map { .init(id: $0) }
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

        await store.send(.conversation(.addAttachments([.init(id: overflow)])))
        await store.finish()

        let alerts = presentedAlerts.withValue { $0 }
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.title, "We currently support only 10 attachments.")
        XCTAssertEqual(alerts.first?.message, "Remove one or more attachments to add another.")
    }

    func testAttachmentIntakeClampCleansUpOverflowAttachmentsPersistedDuringIntake() async {
        let existing = (0..<(ComposerDraft.maxAttachmentCount - 1)).map { _ in UUID() }
        let acceptedID = UUID()
        let overflowID = UUID()
        let intakeJobID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: existing.map { .init(id: $0) }
        )
        initialState.attachmentIntake.jobs[intakeJobID] = .init(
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
                    deleteMany: { ids in
                        deletedIDs.withValue { $0 = ids.sorted { $0.uuidString < $1.uuidString } }
                    }
                )
            )
            $0.textToSpeech = .test()
        }
        store.exhaustivity = .off

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
                    added: [.init(id: acceptedID), .init(id: overflowID)],
                    skippedCount: 0,
                    jobId: intakeJobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[intakeJobID] = nil
            $0.draftSession.drafts[.newConversation] = .init(
                text: "",
                attachments: existing.map { .init(id: $0) } + [.init(id: acceptedID)]
            )
            $0.conversation.presentedError = nil
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [overflowID])
    }

    func testDraftMutationsAreIgnoredWhileSendValidationInFlight() async {
        let existingAttachmentID = UUID()
        let newAttachmentID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.sendValidationState = .validating
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "hello",
            attachments: [.init(id: existingAttachmentID)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.conversation(.updateDraft("mutated")))
        await store.send(.conversation(.addAttachments([.init(id: newAttachmentID)])))
        await store.send(.conversation(.removeAttachment(existingAttachmentID)))
        await store.send(.conversation(.clearAttachments))

        XCTAssertEqual(
            store.state.draftSession.drafts[.newConversation],
            .init(text: "hello", attachments: [.init(id: existingAttachmentID)])
        )
    }

    func testDraftMutationsAreIgnoredWhileEditValidationInFlight() async {
        let conversationID = UUID()
        let existingAttachmentID = UUID()
        let newAttachmentID = UUID()

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editSubmissionPhase = .validating
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "editing",
            attachments: [.init(id: existingAttachmentID)]
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.conversation(.updateDraft("mutated")))
        await store.send(.conversation(.addAttachments([.init(id: newAttachmentID)])))
        await store.send(.conversation(.removeAttachment(existingAttachmentID)))
        await store.send(.conversation(.clearAttachments))

        XCTAssertEqual(
            store.state.draftSession.drafts[.existing(conversationID)],
            .init(text: "editing", attachments: [.init(id: existingAttachmentID)])
        )
    }

    func testRemoveAndClearAttachmentsAreAppliedOnFinish() async {
        let attachmentA = UUID()
        let attachmentB = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "hello",
            attachments: [.init(id: attachmentA), .init(id: attachmentB)]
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

        await store.send(.conversation(.removeAttachment(attachmentA))) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "hello",
                attachments: [.init(id: attachmentB)],
                markedDeleted: [attachmentA]
            )
        }

        XCTAssertEqual(deletedIDs.withValue { $0 }, [])

        await store.send(.conversation(.clearAttachments)) {
            $0.draftSession.drafts[.newConversation] = .init(
                text: "hello",
                attachments: [],
                markedDeleted: [attachmentA, attachmentB]
            )
        }

        XCTAssertEqual(deletedIDs.withValue { $0 }, [])

        await store.send(.conversation(._sendTextValidated("hello")))

        await store.finish()
        XCTAssertEqual(
            deletedIDs.withValue { $0 }.sorted { $0.uuidString < $1.uuidString },
            [attachmentA, attachmentB].sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(store.state.draftSession.drafts[.newConversation], nil)
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.count, 1)
    }

    func testRemovingLastAttachmentFromEmptyDraftCleansUpImmediately() async {
        let attachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "",
            attachments: [.init(id: attachmentID)]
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

        await store.send(.conversation(.removeAttachment(attachmentID))) {
            $0.draftSession.drafts[.newConversation] = nil
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [attachmentID])
        XCTAssertNil(store.state.draftSession.drafts[.newConversation])
    }

    func testClearingAttachmentsFromEmptyDraftCleansUpImmediately() async {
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

        await store.send(.conversation(.clearAttachments)) {
            $0.draftSession.drafts[.newConversation] = nil
        }

        await store.finish()
        XCTAssertEqual(
            Set(deletedIDs.withValue { $0 }),
            Set([attachmentA, attachmentB])
        )
        XCTAssertNil(store.state.draftSession.drafts[.newConversation])
    }

    func testRemovingLastAttachmentFromExistingConversationDraftCleansUpImmediately() async {
        let conversationID = UUID()
        let attachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = conversationID
        initialState.draftSession.activeConversationId = conversationID
        initialState.draftSession.drafts[.existing(conversationID)] = .init(
            text: "",
            attachments: [.init(id: attachmentID)]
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

        await store.send(.conversation(.removeAttachment(attachmentID))) {
            $0.draftSession.drafts[.existing(conversationID)] = nil
        }

        await store.finish()
        XCTAssertEqual(deletedIDs.withValue { $0 }, [attachmentID])
        XCTAssertNil(store.state.draftSession.drafts[.existing(conversationID)])
    }

    func testSendValidatedUsesCurrentDraftAndIgnoresStalePendingSnapshot() async {
        let attachmentID = UUID()
        let deletedAttachmentID = UUID()
        let stalePendingAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "hello",
            attachments: [.init(id: attachmentID)],
            markedDeleted: [deletedAttachmentID]
        )
        initialState.conversation.pendingSendAttachmentIDs = [stalePendingAttachmentID]
        initialState.conversation.sendValidationState = .validating
        initialState.draftSession.shouldClearNewDraftOnAccept = true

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

        await store.send(.conversation(._sendTextValidated("hello")))
        await store.finish()

        XCTAssertEqual(deletedIDs.withValue { $0 }, [deletedAttachmentID])
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.map(\.attachmentIDs), [[attachmentID]])
    }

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
            source: .gallery,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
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
            source: .gallery,
            error: ""
        )
        initialState.attachmentIntake.jobs[intakeA2] = .init(
            owner: .sendOwner(sendRequestA),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )
        initialState.attachmentIntake.jobs[intakeB1] = .init(
            owner: .sendOwner(sendRequestB),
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
                    source: .gallery,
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
                    source: .gallery,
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

    func testConversationDeletedCleansDraftAttachmentsAndFiles() async {
        let deletedConversationID = UUID()
        let otherConversationID = UUID()
        let draftAttachmentID = UUID()
        let markedDeletedID = UUID()
        let sendWorkAttachmentID = UUID()
        let backupAttachmentID = UUID()
        let otherSendWorkID = UUID()
        let unaffectedSendWorkAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = otherConversationID
        initialState.conversation.editingMessage = .init(
            conversationId: deletedConversationID,
            messageId: UUID()
        )
        initialState.draftSession.activeConversationId = otherConversationID
        initialState.draftSession.editingDraftBackup = .init(
            text: "backup",
            attachments: [.init(id: backupAttachmentID)]
        )
        initialState.draftSession.drafts[.existing(deletedConversationID)] = .init(
            text: "draft",
            attachments: [.init(id: draftAttachmentID)],
            markedDeleted: [markedDeletedID]
        )
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: UUID(),
                draftKey: .existing(deletedConversationID),
                attachmentIDs: [sendWorkAttachmentID],
                reboundIntakeJobIDs: [],
                shouldClearNewDraftOnAccept: false,
                phase: .readyToSubmit
            ),
            .init(
                id: otherSendWorkID,
                draftKey: .existing(otherConversationID),
                attachmentIDs: [unaffectedSendWorkAttachmentID],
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
                        deletedIDs.withValue { $0 = ids.sorted { $0.uuidString < $1.uuidString } }
                    }
                )
            )
        }
        store.exhaustivity = .off

        await store.send(
            .conversation(
                .sessionEvent(
                    .conversationDeleted(
                        ConversationDeletedEvent(conversation_id: deletedConversationID)
                    )
                )
            )
        ) {
            $0.conversation.editingMessage = nil
            $0.draftSession.editingDraftBackup = .empty
            $0.draftSession.shouldRestoreDraftOnCancel = true
            $0.draftSession.drafts[.existing(deletedConversationID)] = nil
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: otherSendWorkID,
                    draftKey: .existing(otherConversationID),
                    attachmentIDs: [unaffectedSendWorkAttachmentID],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
        }

        await store.finish()
        XCTAssertEqual(
            deletedIDs.withValue { $0 },
            [backupAttachmentID, draftAttachmentID, markedDeletedID, sendWorkAttachmentID]
                .sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.count, 1)
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.first?.draftKey, .existing(otherConversationID))
    }

    func testActiveConversationCreatedRebindsDraftAttachmentsToConversation() async {
        let conversationID = UUID()
        let draftAttachmentID = UUID()
        let queuedAttachmentID = UUID()
        let sendWorkID = UUID()
        let assignedAttachmentIDs = LockIsolated<[UUID]>([])
        let assignedConversationID = LockIsolated<UUID?>(nil)

        var initialState = ChatRootFeature.State()
        initialState.conversation.activeConversationId = nil
        initialState.draftSession.activeConversationId = nil
        initialState.draftSession.drafts[.newConversation] = .init(
            text: "draft",
            attachments: [.init(id: draftAttachmentID)]
        )
        initialState.draftSession.sendWorkQueue = [
            .init(
                id: sendWorkID,
                draftKey: .newConversation,
                attachmentIDs: [queuedAttachmentID],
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
                    deleteMany: { _ in },
                    assignConversation: { ids, id in
                        assignedAttachmentIDs.withValue { $0 = ids.sorted { $0.uuidString < $1.uuidString } }
                        assignedConversationID.withValue { $0 = id }
                    }
                )
            )
        }
        store.exhaustivity = .off

        await store.send(.conversation(.delegate(.activeConversationCreated(conversationID)))) {
            $0.wasStreaming = false
            $0.draftSession.drafts[.newConversation] = nil
            $0.draftSession.drafts[.existing(conversationID)] = .init(
                text: "draft",
                attachments: [.init(id: draftAttachmentID)]
            )
            $0.draftSession.sendWorkQueue = [
                .init(
                    id: sendWorkID,
                    draftKey: .existing(conversationID),
                    attachmentIDs: [queuedAttachmentID],
                    reboundIntakeJobIDs: [],
                    shouldClearNewDraftOnAccept: false,
                    phase: .readyToSubmit
                )
            ]
        }

        await store.finish()
        XCTAssertEqual(
            assignedAttachmentIDs.withValue { $0 },
            [draftAttachmentID, queuedAttachmentID].sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(assignedConversationID.withValue { $0 }, conversationID)
    }
}
