import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
extension ChatRootFeatureDraftSessionTests {
    private var editProvider: ProviderSnapshot {
        ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Local", baseURL: "http://localhost")
    }

    func testLocalEditRejectsUnavailableOrChangedProviderWithoutDiscardingDraft() async {
        let provider = editProvider
        var revised = provider
        revised.baseURL += "/new"
        let error = AppError.llmProviderUnavailable(capability: .llm)
        let conversationID = UUID()
        let attachmentID = UUID()
        let draft = ComposerDraft(text: "  edited  ", attachments: [.init(id: attachmentID)], markedDeleted: [UUID()])
        for current: ProviderSnapshot? in [nil, revised] {
            var initial = ChatRootFeature.State()
            initial.conversation.activeConversationId = conversationID
            initial.conversation.sessionState = .init(capability: .llm, provider: provider, phase: .connected, failure: nil)
            initial.conversation.editingMessage = .init(conversationId: conversationID, messageId: UUID())
            initial.draftSession.activeConversationId = conversationID
            initial.draftSession.drafts[.existing(conversationID)] = draft
            initial.draftSession.editingDraftBackup = .init(text: "backup")
            let store = makeChatRootFeatureTestStore(initialState: initial)
            let firstRead = LockIsolated(true)
            store.dependencies.chatSelection.llmContext = {
                let first = firstRead.withValue { first in defer { first = false }; return first }
                return .init(selection: nil, provider: first ? provider : current)
            }
            store.dependencies.localMessageFacet.edit = { _ in XCTFail("History must remain unchanged") }
            store.dependencies.localMessageFacet.startResponse = { _ in XCTFail("Rejected edit started a response") }
            await store.send(.conversation(.submitEdit(text: draft.text, attachmentIDs: [attachmentID]))) {
                $0.conversation.editSubmissionPhase = .validating
            }
            await store.receive(.conversation(._editValidationFailed(error.userFacingMessage, appError: error))) {
                $0.conversation.editSubmissionPhase = .idle
                $0.conversation.presentedError = error.userFacingMessage
                $0.conversation.presentedAppError = error
                $0.draftSession.shouldRestoreDraftOnCancel = true
            }
            await store.finish()
            XCTAssertEqual(store.state.conversation.editingMessage, initial.conversation.editingMessage)
            XCTAssertEqual(store.state.draftSession.drafts[.existing(conversationID)], draft)
            XCTAssertEqual(store.state.draftSession.editingDraftBackup, initial.draftSession.editingDraftBackup)
        }
    }

    func testSubmitEditWithoutRequiredModelKeepsEditorAndDraft() async {
        let id = UUID(), messageID = UUID(), attachmentID = UUID()
        let draft = ComposerDraft(text: "edited question", attachments: [.init(id: attachmentID)], markedDeleted: [UUID()])
        let error = AppError(code: .inference(.modelSelectionMissing))
        for kind: ProviderKind in [.http, .serverBacked] {
            let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: kind, label: "Test", baseURL: "http://localhost")
            let selection = RoleSelectionSnapshot<LLMParams>(instanceId: provider.id, resourceID: "", params: nil, updatedAt: Date())
            var initial = ChatRootFeature.State()
            initial.conversation.activeConversationId = id
            initial.conversation.sessionState = makeSessionState(provider: provider)
            initial.conversation.editingMessage = .init(conversationId: id, messageId: messageID)
            initial.draftSession.activeConversationId = id
            initial.draftSession.drafts[.existing(id)] = draft
            initial.draftSession.editingDraftBackup = .init(text: "unsent draft")
            let store = makeChatRootFeatureTestStore(initialState: initial)
            store.dependencies.appSettings = .live(store: Store(initialState: .init(useMacInferenceSettingsForServerBacked: false)) { AppSettingsFeature() })
            store.dependencies.chatSelection.llmContext = { .init(selection: selection, provider: provider) }
            store.dependencies.localMessageFacet.edit = { _ in XCTFail("Rejected edit modified history") }
            store.dependencies.serverBackedMessageFacet.edit = { _ in XCTFail("Rejected edit was sent to server") }
            await store.send(.conversation(.submitEdit(text: draft.text, attachmentIDs: [attachmentID]))) {
                $0.conversation.editSubmissionPhase = .validating
            }
            await store.receive(.conversation(._editValidationFailed(error.userFacingMessage, appError: error))) {
                $0.conversation.editSubmissionPhase = .idle
                $0.conversation.presentedError = error.userFacingMessage
                $0.conversation.presentedAppError = error
                $0.draftSession.shouldRestoreDraftOnCancel = true
            }
            await store.finish()
            XCTAssertEqual(store.state.conversation.editingMessage, initial.conversation.editingMessage)
            XCTAssertEqual(store.state.draftSession.drafts[.existing(id)], draft)
            XCTAssertEqual(store.state.draftSession.editingDraftBackup, initial.draftSession.editingDraftBackup)
        }
    }

    func testLocalEditRouteChangedAtFacetAdmissionPreservesHistoryInferenceAndDraft() async throws {
        let provider = editProvider
        var replacement = provider
        replacement.baseURL += "/new"
        let id = UUID(), messageID = UUID(), attachmentID = UUID()
        let storage = try Storage.makeInMemoryTestStorage()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        try await storage.messages.insert(.init(id: messageID, conversationId: id, seq: 0, role: .user,
                                               text: "original", createdAt: localFacetFixedDate, updatedAt: localFacetFixedDate))
        let history = try await storage.messages.historySnapshots(conversationId: id)
        let runtime = ConversationRuntimeStore()
        let gate = AsyncStream<Void>.makeStream()
        let inference = Task { for await _ in gate.stream {} }
        defer { gate.continuation.finish() }
        await runtime.setActive(conversationId: id, inferenceId: UUID(), task: inference)
        let facet = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages,
                                      inferenceRunner: InferenceRunnerStub(), eventEmitter: TestEventEmitter(),
                                      runtimeStore: runtime, dateProvider: .live,
                                      inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: replacement)))
        let draft = ComposerDraft(text: "edited", attachments: [.init(id: attachmentID)], markedDeleted: [UUID()])
        var initial = ChatRootFeature.State()
        initial.conversation.activeConversationId = id
        initial.conversation.sessionState = makeSessionState(provider: provider)
        initial.conversation.editingMessage = .init(conversationId: id, messageId: messageID)
        initial.draftSession.activeConversationId = id
        initial.draftSession.drafts[.existing(id)] = draft
        initial.draftSession.editingDraftBackup = .init(text: "backup")
        let store = makeChatRootFeatureTestStore(initialState: initial)
        let selection = RoleSelectionSnapshot<LLMParams>(instanceId: provider.id, resourceID: "test-model", params: nil, updatedAt: Date())
        store.dependencies.chatSelection.llmContext = { .init(selection: selection, provider: provider) }
        store.dependencies.localMessageFacet.edit = { try await facet.edit($0) }
        store.dependencies.localMessageFacet.startResponse = { _ in XCTFail("Rejected edit started a response") }

        await store.send(.conversation(.submitEdit(text: draft.text, attachmentIDs: [attachmentID]))) {
            $0.conversation.editSubmissionPhase = .validating
        }
        await store.receive(.conversation(._editValidated(text: draft.text, attachmentIDs: [attachmentID], provider: provider, selection: selection))) {
            $0.conversation.editSubmissionPhase = .requestInFlight
        }
        let error = AppError.llmProviderUnavailable(capability: .llm)
        await store.receive(.conversation(._editValidationFailed(error.userFacingMessage, appError: error))) {
            $0.conversation.editSubmissionPhase = .idle
            $0.conversation.presentedError = error.userFacingMessage
            $0.conversation.presentedAppError = error
            $0.draftSession.shouldRestoreDraftOnCancel = true
        }
        await store.finish()
        let remaining = try await storage.messages.historySnapshots(conversationId: id)
        XCTAssertEqual(remaining, history)
        XCTAssertFalse(inference.isCancelled)
        XCTAssertEqual(store.state.conversation.editingMessage, initial.conversation.editingMessage)
        XCTAssertEqual(store.state.draftSession.drafts[.existing(id)], draft)
        XCTAssertEqual(store.state.draftSession.editingDraftBackup, initial.draftSession.editingDraftBackup)
    }

    func testEditValidatedRunsCleanupAndRestoresBackupDraft() async {
        let provider = editProvider
        let conversationID = UUID()
        let messageID = UUID()
        let backupAttachmentID = UUID()
        let removedAttachmentID = UUID()
        let deletedIDs = LockIsolated<[UUID]>([])

        var initialState = ChatRootFeature.State()
        initialState.conversation.sessionState = .init(capability: .llm, provider: provider, phase: .connected, failure: nil)
        initialState.conversation.activeConversationId = conversationID
        initialState.conversation.editingMessage = .init(conversationId: conversationID, messageId: messageID)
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [backupAttachmentID], provider: provider, selection: nil)))
        await store.receive(.conversation(._localEditAccepted)) {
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

        let provider = editProvider
        var initialState = ChatRootFeature.State()
        initialState.conversation.sessionState = .init(capability: .llm, provider: provider, phase: .connected, failure: nil)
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [editAttachmentID], provider: provider, selection: nil)))
        await store.receive(.conversation(._localEditAccepted))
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
        XCTAssertEqual(alerts.first?.title, "Some attachment items were skipped. Only images are supported.")
        XCTAssertEqual(alerts.first?.message, "Attach images and try again.")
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

        let provider = editProvider
        var initialState = ChatRootFeature.State()
        initialState.conversation.sessionState = .init(capability: .llm, provider: provider, phase: .connected, failure: nil)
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

        await store.send(.conversation(._editValidated(text: "edited", attachmentIDs: [sentAttachmentID], provider: provider, selection: nil)))
        await store.receive(.conversation(._localEditAccepted)) {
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
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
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
