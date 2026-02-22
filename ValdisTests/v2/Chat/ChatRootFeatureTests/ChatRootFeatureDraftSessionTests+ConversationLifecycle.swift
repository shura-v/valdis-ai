import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
extension ChatRootFeatureDraftSessionTests {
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
