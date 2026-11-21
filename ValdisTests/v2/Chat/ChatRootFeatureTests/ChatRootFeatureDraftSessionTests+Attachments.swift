import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
extension ChatRootFeatureDraftSessionTests {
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

        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .serverBacked, label: "Server", baseURL: "wss://example.test")
        await store.send(.conversation(._sendTextValidated("hello", provider: provider, selection: nil)))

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

        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .serverBacked, label: "Server", baseURL: "wss://example.test")
        await store.send(.conversation(._sendTextValidated("hello", provider: provider, selection: nil)))
        await store.finish()

        XCTAssertEqual(deletedIDs.withValue { $0 }, [deletedAttachmentID])
        XCTAssertEqual(store.state.draftSession.sendWorkQueue.map(\.attachmentIDs), [[attachmentID]])
    }

}
