import Dependencies
import Logging
import XCTest
@testable import Valdis

extension HistoryClientStateTests {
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

}
