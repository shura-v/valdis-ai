import Dependencies
import Logging
import XCTest
@testable import Valdis

final class HistoryClientStateTests: XCTestCase {
    private var storage: Storage!
    private var historyStateRepo: HistoryStateRepo!
    private var historySyncStateClient: HistorySyncStateClient!
    private let logger = Logger(label: "HistoryClientStateTests")

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try Storage.makeInMemoryTestStorage()
        historyStateRepo = storage.historyState
        historySyncStateClient = HistorySyncStateClient(historyStateRepo: historyStateRepo, logger: logger)
    }

    override func tearDownWithError() throws {
        historySyncStateClient = nil
        historyStateRepo = nil
        storage = nil
        try super.tearDownWithError()
    }

    func testStateReflectsPersistedInitialSyncFlag() async throws {
        let conversationID = UUID()
        let stubSessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let makeHistoryClient: () -> HistoryClient = {
            withDependencies {
                $0.historySyncStateClient = self.historySyncStateClient
                $0.capabilitySessions = stubSessions
                $0.messages = .testValue
                $0.storageClient = .unimplemented
            } operation: {
                HistoryClient.live(logger: self.logger)
            }
        }

        let initialClient = makeHistoryClient()
        let initialState = await initialClient.state(conversationID)
        XCTAssertFalse(initialState.hasCompletedInitialSync)

        try await historySyncStateClient.markInitialSyncCompleted(for: conversationID)

        let rehydratedClient = makeHistoryClient()
        let rehydratedState = await rehydratedClient.state(conversationID)
        XCTAssertTrue(rehydratedState.hasCompletedInitialSync)
    }

    func testDoesNotAutoRespondBeforeInitialSyncCompletes() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        try await storage.messages.upsert(userMessage)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "https://example.com"
        )

        let sessionHolder = SessionStateHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let transport = TestTransportConnection(recorder: transportRecorder)
        let historySession = HistorySession(mode: .sharedWithLlm, transport: transport)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                await body(historySession)
            },
            historySessionSnapshot: { historySession },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        _ = await historyClient.state(conversationID)

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let disconnectingState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .disconnecting,
            failure: SessionFailure(reason: .networkLost, message: nil, occurredAt: now.addingTimeInterval(1))
        )

        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        try await Task.sleep(nanoseconds: 50_000_000)

        let reconnectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(reconnectedState)
        continuation.yield(reconnectedState)
        try await Task.sleep(nanoseconds: 100_000_000)

        continuation.finish()

        _ = historyClient // keep strong reference during async work

        let responseEvents = await transportRecorder.responses()
        XCTAssertTrue(responseEvents.isEmpty)
    }


    func testSyncWaitsForHistoryTransportBeforeDispatch() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let syncTask = Task { await historyClient.syncConversation(conversationID) }

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(syncTask.isCancelled)

        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))
        continuation.yield(connectedState)
        try await Task.sleep(nanoseconds: 50_000_000)
        continuation.finish()

        let status = await syncTask.value
        XCTAssertEqual(status, HistorySyncStatus.success)
    }

    func testSyncDoesNotIncludeMessagesAtOrBeforeCursor() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let messageID = UUID()
        let syncedMessage = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "offline note",
            createdAt: now,
            updatedAt: now
        )
        try await storage.messages.upsert(syncedMessage)
        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(lastUpdatedAt: now, lastMessageID: messageID),
            for: conversationID
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, HistorySyncStatus.success)

        let requests = await transportRecorder.historySyncRequests()
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else {
            XCTFail("Missing history sync request")
            return
        }

        XCTAssertTrue(request.messages.isEmpty)
        continuation.finish()
    }

    func testSyncDispatchesAttachmentPreflightUsingHistoryCursorAndSkipsDeletedMessages() async throws {
        let conversationID = UUID()
        let now = Date()
        let attachmentID = UUID()
        let deletedAttachmentID = UUID()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                role: .user,
                text: "",
                createdAt: now,
                updatedAt: now,
                attachmentIDs: [attachmentID]
            )
        )
        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 2,
                isDeleted: true,
                role: .user,
                text: "",
                createdAt: now,
                updatedAt: now.addingTimeInterval(1),
                attachmentIDs: [deletedAttachmentID]
            )
        )

        let cursor = HistorySyncCursor(
            lastUpdatedAt: now.addingTimeInterval(-1),
            lastMessageID: nil
        )
        try await historySyncStateClient.saveCursor(cursor, for: conversationID)

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .success)

        let preflightRequests = await transportRecorder.recordedAttachmentPreflightRequests()
        XCTAssertEqual(preflightRequests.count, 1)
        guard let preflightRequest = preflightRequests.first else {
            XCTFail("Missing preflight request")
            continuation.finish()
            return
        }
        XCTAssertEqual(preflightRequest.conversation_id, conversationID)
        XCTAssertEqual(preflightRequest.cursor.lastMessageID, cursor.lastMessageID)
        XCTAssertEqual(
            preflightRequest.cursor.lastUpdatedAt.timeIntervalSince1970,
            cursor.lastUpdatedAt.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertEqual(preflightRequest.candidate_attachment_ids, [attachmentID])

        continuation.finish()
    }

    func testSyncUploadsMissingAttachmentsBeforeHistorySyncRequest() async throws {
        let conversationID = UUID()
        let messageID = UUID()
        let attachmentID = UUID()
        let serverOnlyAttachmentID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        try await storage.messages.upsert(
            MessageSnapshot(
                id: messageID,
                conversationId: conversationID,
                seq: 1,
                role: .user,
                text: "upload",
                createdAt: now,
                updatedAt: now,
                attachmentIDs: [attachmentID]
            )
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "wss://localhost"
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            inventory: []
        )
        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(
            recorder: transportRecorder,
            preflightUploadIDs: [attachmentID],
            preflightDownloadIDs: [serverOnlyAttachmentID]
        )
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let uploadRecorder = UploadedAttachmentRecorder()
        let downloadRecorder = DownloadedAttachmentRecorder()
        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(
                logger: logger,
                attachmentBinaryResolver: AttachmentBinaryResolver { ids in
                    ids.map { id in
                        ResolvedAttachmentBinary(
                            id: id,
                            kind: .image,
                            mimeType: "image/jpeg",
                            fileURL: URL(fileURLWithPath: "/tmp/\(id.uuidString).jpg"),
                            bytes: Data([1, 2, 3])
                        )
                    }
                },
                attachmentUploadClient: AttachmentUploadClient { provider, conversationID, attachment in
                    await uploadRecorder.record(
                        providerKind: provider.kind,
                        conversationID: conversationID,
                        attachmentID: attachment.id
                    )
                    return attachment.id
                },
                attachmentDownloadClient: AttachmentDownloadClient { provider, conversationID, attachmentID in
                    await downloadRecorder.record(
                        providerKind: provider.kind,
                        conversationID: conversationID,
                        attachmentID: attachmentID
                    )
                    return attachmentID
                }
            )
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, .success)

        let uploadedIDs = await uploadRecorder.uploadedAttachmentIDs()
        XCTAssertEqual(uploadedIDs, [attachmentID])
        let uploadConversationIDs = await uploadRecorder.uploadConversationIDs()
        XCTAssertEqual(uploadConversationIDs, [conversationID])
        let downloadedIDs = await downloadRecorder.downloadedAttachmentIDs()
        XCTAssertEqual(downloadedIDs, [serverOnlyAttachmentID])
        let downloadConversationIDs = await downloadRecorder.downloadConversationIDs()
        XCTAssertEqual(downloadConversationIDs, [conversationID])

        let historyRequests = await transportRecorder.historySyncRequests()
        XCTAssertEqual(historyRequests.count, 1)
        continuation.finish()
    }

    func testSyncPreflightFailureDoesNotFallbackToHistoryRequest() async throws {
        let conversationID = UUID()
        let attachmentID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )
        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                role: .user,
                text: "sync",
                createdAt: now,
                updatedAt: now,
                attachmentIDs: [attachmentID]
            )
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "wss://localhost"
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            inventory: []
        )
        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = PreflightFailureTransportConnection(
            recorder: transportRecorder,
            errorMessage: "preflight failed"
        )
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(
                logger: logger,
                attachmentBinaryResolver: AttachmentBinaryResolver { _ in
                    XCTFail("Attachment resolver should not run when preflight fails")
                    return []
                },
                attachmentUploadClient: AttachmentUploadClient { _, _, _ in
                    XCTFail("Upload should not run when preflight fails")
                    return UUID()
                },
                attachmentDownloadClient: AttachmentDownloadClient { _, _, _ in
                    XCTFail("Download should not run when preflight fails")
                    return UUID()
                }
            )
        }

        let status = await historyClient.syncConversation(conversationID)
        guard case .failed = status else {
            XCTFail("Expected failed status")
            continuation.finish()
            return
        }

        let preflightRequests = await transportRecorder.recordedAttachmentPreflightRequests()
        XCTAssertEqual(preflightRequests.count, 1)
        let historyRequests = await transportRecorder.historySyncRequests()
        XCTAssertTrue(historyRequests.isEmpty)
        continuation.finish()
    }

    func testSyncUploadFailureDoesNotFallbackToHistoryRequest() async throws {
        let conversationID = UUID()
        let attachmentID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let uploadCalls = LockIsolated(0)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )
        try await storage.messages.upsert(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                role: .user,
                text: "sync",
                createdAt: now,
                updatedAt: now,
                attachmentIDs: [attachmentID]
            )
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "wss://localhost"
        )
        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            inventory: []
        )
        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(
            recorder: transportRecorder,
            preflightUploadIDs: [attachmentID],
            preflightDownloadIDs: []
        )
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(
                logger: logger,
                attachmentBinaryResolver: AttachmentBinaryResolver { ids in
                    ids.map { id in
                        ResolvedAttachmentBinary(
                            id: id,
                            kind: .image,
                            mimeType: "image/jpeg",
                            fileURL: URL(fileURLWithPath: "/tmp/\(id.uuidString).jpg"),
                            bytes: Data([1, 2, 3])
                        )
                    }
                },
                attachmentUploadClient: AttachmentUploadClient { _, _, _ in
                    uploadCalls.withValue { $0 += 1 }
                    throw NSError(domain: "HistoryClientStateTests", code: 1)
                },
                attachmentDownloadClient: AttachmentDownloadClient { _, _, _ in
                    XCTFail("Download should not run when upload fails")
                    return UUID()
                }
            )
        }

        let status = await historyClient.syncConversation(conversationID)
        guard case .failed = status else {
            XCTFail("Expected failed status")
            continuation.finish()
            return
        }

        XCTAssertEqual(uploadCalls.withValue { $0 }, 1)
        let historyRequests = await transportRecorder.historySyncRequests()
        XCTAssertTrue(historyRequests.isEmpty)
        continuation.finish()
    }

    func testSyncIncludesEditedHeadAndSoftDeletedTailAfterStaleCursor() async throws {
        let conversationID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: base,
            state: .idle
        )

        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let thirdMessageID = UUID()
        let fourthMessageID = UUID()

        let firstMessage = MessageSnapshot(
            id: firstMessageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "First",
            createdAt: base.addingTimeInterval(1),
            updatedAt: base.addingTimeInterval(1)
        )
        let secondMessage = MessageSnapshot(
            id: secondMessageID,
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Second",
            createdAt: base.addingTimeInterval(2),
            updatedAt: base.addingTimeInterval(2)
        )
        let thirdMessage = MessageSnapshot(
            id: thirdMessageID,
            conversationId: conversationID,
            seq: 3,
            isDeleted: false,
            role: .user,
            text: "Third",
            createdAt: base.addingTimeInterval(3),
            updatedAt: base.addingTimeInterval(3)
        )
        let fourthMessage = MessageSnapshot(
            id: fourthMessageID,
            conversationId: conversationID,
            seq: 4,
            isDeleted: false,
            role: .assistant,
            text: "Fourth",
            createdAt: base.addingTimeInterval(4),
            updatedAt: base.addingTimeInterval(4)
        )

        try await storage.messages.upsert(firstMessage)
        try await storage.messages.upsert(secondMessage)
        try await storage.messages.upsert(thirdMessage)
        try await storage.messages.upsert(fourthMessage)

        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(
                lastUpdatedAt: secondMessage.updatedAt,
                lastMessageID: secondMessage.id
            ),
            for: conversationID
        )

        _ = try await storage.messages.updateText(
            firstMessageID,
            text: "First edited",
            updatedAt: base.addingTimeInterval(5)
        )
        _ = try await storage.messages.markDeletedAfter(
            reference: secondMessage,
            updatedAt: base.addingTimeInterval(6)
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, HistorySyncStatus.success)

        let requests = await transportRecorder.historySyncRequests()
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else {
            XCTFail("Missing history sync request")
            return
        }

        let sentByID = Dictionary(
            uniqueKeysWithValues: request.messages.map { ($0.id, $0) }
        )
        XCTAssertEqual(Set(sentByID.keys), Set([firstMessageID, thirdMessageID, fourthMessageID]))
        XCTAssertEqual(sentByID[firstMessageID]?.text, "First edited")
        XCTAssertEqual(sentByID[firstMessageID]?.isDeleted, false)
        XCTAssertEqual(sentByID[thirdMessageID]?.isDeleted, true)
        XCTAssertEqual(sentByID[fourthMessageID]?.isDeleted, true)

        continuation.finish()
    }

    func testReconnectResendsAllMessagesAfterLastSyncCursor() async throws {
        let conversationID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_500)

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: base,
            state: .idle
        )

        let firstMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "First",
            createdAt: base.addingTimeInterval(1),
            updatedAt: base.addingTimeInterval(1)
        )
        let secondMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Second",
            createdAt: base.addingTimeInterval(2),
            updatedAt: base.addingTimeInterval(2)
        )
        let thirdMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 3,
            isDeleted: false,
            role: .user,
            text: "Third",
            createdAt: base.addingTimeInterval(3),
            updatedAt: base.addingTimeInterval(3)
        )

        try await storage.messages.upsert(firstMessage)
        try await storage.messages.upsert(secondMessage)
        try await storage.messages.upsert(thirdMessage)

        try await historySyncStateClient.saveCursor(
            HistorySyncCursor(
                lastUpdatedAt: firstMessage.updatedAt,
                lastMessageID: firstMessage.id
            ),
            for: conversationID
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let disconnectingState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .disconnecting,
            failure: SessionFailure(
                reason: .networkLost,
                message: nil,
                occurredAt: base.addingTimeInterval(10)
            )
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)
        await sessionHolder.set(disconnectingState)
        continuation.yield(disconnectingState)
        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let transportRecorder = HistoryTransportRecorder()
        let transport = HistorySyncTransportConnection(recorder: transportRecorder)
        await historySessionHolder.set(HistorySession(mode: .sharedWithLlm, transport: transport))

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let status = await historyClient.syncConversation(conversationID)
        XCTAssertEqual(status, HistorySyncStatus.success)

        let requests = await transportRecorder.historySyncRequests()
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else {
            XCTFail("Missing history sync request")
            return
        }

        let sentIDs = Set(request.messages.map(\.id))
        XCTAssertEqual(sentIDs, Set([secondMessage.id, thirdMessage.id]))
        XCTAssertFalse(sentIDs.contains(firstMessage.id))

        continuation.finish()
    }

    func testSyncCancellationWhileWaitingDoesNotFailConversation() async throws {
        let conversationID = UUID()
        let now = Date()

        try await storage.conversations.create(
            id: conversationID,
            title: nil,
            createdAt: now,
            state: .idle
        )

        let sessionHolder = SessionStateHolder()
        let historySessionHolder = HistorySessionHolder()
        let stream = AsyncStream<SessionState>.makeStream()
        let continuation = stream.continuation

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://example.com"
        )

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await sessionHolder.set(connectedState)
        continuation.yield(connectedState)

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionHolder.get()
            },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return stream.stream
            },
            observeHistory: { _ in stream.stream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                if let session = await historySessionHolder.get() {
                    await body(session)
                }
            },
            historySessionSnapshot: {
                await historySessionHolder.get()
            },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let historyClient = withDependencies {
            $0.historySyncStateClient = historySyncStateClient
            $0.capabilitySessions = capabilitySessions
            $0.storageClient = .live(storage: storage)
            $0.messages = .live(repo: storage.messages)
        } operation: {
            HistoryClient.live(logger: logger)
        }

        let syncTask = Task { await historyClient.syncConversation(conversationID) }

        try await Task.sleep(nanoseconds: 50_000_000)
        syncTask.cancel()

        let status = await syncTask.value
        XCTAssertEqual(status, HistorySyncStatus.skipped)

        let pipelineState = await historyClient.state(conversationID)
        XCTAssertEqual(pipelineState.phase, HistoryConversationPipelineState.Phase.waitingForSession)
    }
}

private actor SessionStateHolder {
    private var state: SessionState?

    func set(_ newState: SessionState?) {
        state = newState
    }

    func get() -> SessionState? {
        state
    }
}

actor HistoryTransportRecorder {
    private var itemEvents: [ConversationItemsCreateEvent] = []
    private var responseEvents: [ConversationResponseCreateEvent] = []
    private var historyRequests: [HistorySyncRequestEvent] = []
    private var attachmentPreflightRequests: [AttachmentSyncPreflightRequestEvent] = []

    func record(_ command: TransportCommand) {
        guard case let .realtime(envelope) = command.payload else { return }
        if let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            attachmentPreflightRequests.append(request)
        } else if let request = envelope.decode(HistorySyncRequestEvent.self) {
            historyRequests.append(request)
        } else if let items = envelope.decode(ConversationItemsCreateEvent.self) {
            itemEvents.append(items)
        } else if let response = envelope.decode(ConversationResponseCreateEvent.self) {
            responseEvents.append(response)
        }
    }

    func items() -> [ConversationItemsCreateEvent] {
        itemEvents
    }

    func responses() -> [ConversationResponseCreateEvent] {
        responseEvents
    }

    func historySyncRequests() -> [HistorySyncRequestEvent] {
        historyRequests
    }

    func recordedAttachmentPreflightRequests() -> [AttachmentSyncPreflightRequestEvent] {
        attachmentPreflightRequests
    }
}

actor TestTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder

    init(policy: SessionPolicy = SessionPolicy(), recorder: HistoryTransportRecorder) {
        self.policy = policy
        self.recorder = recorder
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor HistorySyncTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let preflightUploadIDs: [UUID]
    private let preflightDownloadIDs: [UUID]

    init(
        policy: SessionPolicy = SessionPolicy(),
        recorder: HistoryTransportRecorder,
        preflightUploadIDs: [UUID] = [],
        preflightDownloadIDs: [UUID] = []
    ) {
        self.policy = policy
        self.recorder = recorder
        self.preflightUploadIDs = preflightUploadIDs
        self.preflightDownloadIDs = preflightDownloadIDs
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard
            case let .realtime(envelope) = command.payload
        else {
            return
        }

        if envelope.type == .attachmentSyncPreflightRequest,
           let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            let response = AttachmentSyncPreflightResponseEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                upload_attachment_ids: preflightUploadIDs,
                download_attachment_ids: preflightDownloadIDs
            )
            let responseEnvelope = try RealtimeEventEnvelope(response)
            eventContinuation.yield(.message(responseEnvelope))
            return
        }

        guard envelope.type == .historySyncRequest,
              let request = envelope.decode(HistorySyncRequestEvent.self) else {
            return
        }

        let response = HistorySyncResponseEvent(
            request_id: request.request_id,
            conversation_id: request.conversation_id,
            cursor: request.cursor,
            messages: []
        )
        let responseEnvelope = try RealtimeEventEnvelope(response)
        eventContinuation.yield(.message(responseEnvelope))
        eventContinuation.finish()
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor PreflightFailureTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let errorMessage: String

    init(
        policy: SessionPolicy = SessionPolicy(),
        recorder: HistoryTransportRecorder,
        errorMessage: String
    ) {
        self.policy = policy
        self.recorder = recorder
        self.errorMessage = errorMessage
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard
            case let .realtime(envelope) = command.payload,
            envelope.type == .attachmentSyncPreflightRequest,
            let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self)
        else {
            return
        }

        let payload = RealtimeErrorPayload(
            message: errorMessage,
            details: ["request_id": request.request_id.uuidString.lowercased()]
        )
        let errorEvent = ErrorEvent(error: payload)
        let responseEnvelope = try RealtimeEventEnvelope(errorEvent)
        eventContinuation.yield(.message(responseEnvelope))
        eventContinuation.finish()
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

private actor UploadedAttachmentRecorder {
    private var records: [(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID)] = []

    func record(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID) {
        records.append((
            providerKind: providerKind,
            conversationID: conversationID,
            attachmentID: attachmentID
        ))
    }

    func uploadedAttachmentIDs() -> [UUID] {
        records.map(\.attachmentID)
    }

    func uploadConversationIDs() -> [UUID] {
        records.map(\.conversationID)
    }
}

private actor DownloadedAttachmentRecorder {
    private var records: [(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID)] = []

    func record(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID) {
        records.append((
            providerKind: providerKind,
            conversationID: conversationID,
            attachmentID: attachmentID
        ))
    }

    func downloadedAttachmentIDs() -> [UUID] {
        records.map(\.attachmentID)
    }

    func downloadConversationIDs() -> [UUID] {
        records.map(\.conversationID)
    }
}

private actor HistorySessionHolder {
    private var session: HistorySession?

    func set(_ newValue: HistorySession?) {
        session = newValue
    }

    func get() -> HistorySession? {
        session
    }
}
