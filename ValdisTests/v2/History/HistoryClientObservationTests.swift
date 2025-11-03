import Dependencies
import Foundation
import Logging
import XCTest
@testable import Valdis

@MainActor
final class HistoryClientObservationTests: XCTestCase {
    func testObservationHydratesFromDurableStorage() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let historyStateClient = HistorySyncStateClient(historyStateRepo: storage.historyState)
        let conversationID = UUID()
        let now = Date()

        let conversationSnapshot = ConversationSnapshot(
            id: conversationID,
            title: "Demo",
            createdAt: now,
            lastActivityAt: now,
            state: .idle
        )
        try await storage.conversations.upsert(conversationSnapshot)

        let messageSnapshot = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Hello world",
            createdAt: now,
            updatedAt: now
        )
        try await storage.messages.upsert(messageSnapshot)

        let expectedCursor = HistorySyncCursor(
            lastUpdatedAt: now,
            lastMessageID: messageSnapshot.id
        )
        try await historyStateClient.saveCursor(expectedCursor, for: conversationID)

        let capabilitySessions = CapabilitySessionsClient(
            current: { _ in nil },
            observe: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = StorageClient.live(storage: storage)
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.chatRealtime = .testValue
        } operation: {
            HistoryClient.live(logger: Logger(label: "Test.HistoryClient"))
        }

        let recorder = HistoryEventRecorder()
        let didHydrate = expectation(description: "didHydrate")

        let streamTask = Task {
            for await event in historyClient.observeConversation(conversationID) {
                await recorder.append(event)
                if case .didHydrate = event {
                    didHydrate.fulfill()
                }
            }
        }

        await fulfillment(of: [didHydrate], timeout: 1.0)

        streamTask.cancel()
        await streamTask.value

        let events = await recorder.events()
        XCTAssertEqual(events.first, .willHydrate)

        XCTAssertTrue(
            events.contains { event in
                if case .event(.mutation(.upsertConversation(conversationSnapshot))) = event {
                    return true
                }
                return false
            }
        )

        XCTAssertTrue(
            events.contains { event in
                if case .event(.mutation(.upsertMessage(messageSnapshot))) = event {
                    return true
                }
                return false
            }
        )

        XCTAssertTrue(events.contains(.didHydrate))

        XCTAssertTrue(
            events.contains { event in
                if case .event(.cursorAdvanced(expectedCursor)) = event {
                    return true
                }
                return false
            }
        )
    }

    func testObservationEmitsEventsAfterSync() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let historyStateClient = HistorySyncStateClient(historyStateRepo: storage.historyState)
        let conversationID = UUID()
        let providerID = UUID()
        let now = Date()

        let provider = ProviderSnapshot(
            id: providerID,
            capability: .history,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://history.example"
        )
        let sessionState = SessionState(
            capability: .history,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            revision: 1,
            lastTransitionAt: now,
            failure: nil
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                capability == .history ? sessionState : nil
            },
            observe: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                await body(HistorySession(mode: .dedicated))
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let responseCursor = HistorySyncCursor(
            lastUpdatedAt: now.addingTimeInterval(5),
            lastMessageID: UUID()
        )
        let responseMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Synchronized",
            createdAt: now.addingTimeInterval(1),
            updatedAt: now.addingTimeInterval(1)
        )

        var realtime = ChatRealtimeClient.testValue
        realtime.connectionState = { @MainActor in .connected }
        realtime.waitUntilConnected = { _ in true }
        realtime.emitWithAck = { request, _, _, _ in
            guard let syncRequest = request as? HistorySyncRequestEvent else {
                XCTFail("Unexpected event type: \(type(of: request))")
                return request
            }
            XCTAssertEqual(syncRequest.conversation_id, conversationID)
            XCTAssertTrue(syncRequest.messages.isEmpty)
            let response = HistorySyncResponseEvent(
                request_id: syncRequest.request_id,
                conversation_id: conversationID,
                cursor: responseCursor,
                messages: [responseMessage]
            )
            return response
        }

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = StorageClient.live(storage: storage)
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.chatRealtime = realtime
            $0.sessionPolicy = SessionPolicy(requestTimeout: .milliseconds(100))
        } operation: {
            HistoryClient.live(logger: Logger(label: "Test.HistoryClient"))
        }

        let recorder = HistoryEventRecorder()
        let didHydrate = expectation(description: "didHydrate")
        let mutationReceived = expectation(description: "mutationReceived")

        let streamTask = Task {
            for await event in historyClient.observeConversation(conversationID) {
                await recorder.append(event)
                switch event {
                case .didHydrate:
                    didHydrate.fulfill()
                case let .event(.mutation(.upsertMessage(message))):
                    if message.id == responseMessage.id {
                        mutationReceived.fulfill()
                    }
                default:
                    break
                }
            }
        }

        await fulfillment(of: [didHydrate], timeout: 1.0)
        await historyClient.syncConversation(conversationID)
        await fulfillment(of: [mutationReceived], timeout: 1.0)

        streamTask.cancel()
        await streamTask.value

        let events = await recorder.events()
        XCTAssertTrue(events.contains(.event(.mutation(.upsertMessage(responseMessage)))))
        XCTAssertTrue(events.contains(.event(.cursorAdvanced(responseCursor))))

        let storedMessages = try await storage.messages.orderedMessages(conversationId: conversationID)
        XCTAssertEqual(storedMessages, [responseMessage])
        let storedCursor = await historyStateClient.loadCursor(for: conversationID)
        XCTAssertEqual(storedCursor, responseCursor)
    }

    func testSyncRequestIncludesDurableMessagesSinceCursor() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let historyStateClient = HistorySyncStateClient(historyStateRepo: storage.historyState)
        let conversationID = UUID()
        let providerID = UUID()
        let now = Date()

        let provider = ProviderSnapshot(
            id: providerID,
            capability: .history,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://history.example"
        )
        let sessionState = SessionState(
            capability: .history,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            revision: 1,
            lastTransitionAt: now,
            failure: nil
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                capability == .history ? sessionState : nil
            },
            observe: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                await body(HistorySession(mode: .dedicated))
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let earlierMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Earlier",
            createdAt: now.addingTimeInterval(-20),
            updatedAt: now.addingTimeInterval(-20)
        )
        let latestMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "Latest",
            createdAt: now.addingTimeInterval(-5),
            updatedAt: now.addingTimeInterval(-5)
        )

        try await storage.messages.upsert(earlierMessage)
        try await storage.messages.upsert(latestMessage)

        let cursor = HistorySyncCursor(
            lastUpdatedAt: now.addingTimeInterval(-10),
            lastMessageID: nil
        )
        try await historyStateClient.saveCursor(cursor, for: conversationID)

        let recorder = HistorySyncRequestRecorder()
        let storageClient = StorageClient.live(storage: storage)

        var realtime = ChatRealtimeClient.testValue
        realtime.connectionState = { @MainActor in .connected }
        realtime.waitUntilConnected = { _ in true }
        realtime.emitWithAck = { request, _, _, _ in
            guard let syncRequest = request as? HistorySyncRequestEvent else {
                XCTFail("Unexpected event type: \(type(of: request))")
                return request
            }
            await recorder.capture(syncRequest)
            return HistorySyncResponseEvent(
                request_id: syncRequest.request_id,
                conversation_id: conversationID,
                cursor: HistorySyncCursor(lastUpdatedAt: now, lastMessageID: nil),
                messages: []
            )
        }

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = storageClient
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.chatRealtime = realtime
            $0.sessionPolicy = SessionPolicy(requestTimeout: .milliseconds(100))
        } operation: {
            HistoryClient.live(logger: Logger(label: "Test.HistoryClient"))
        }

        await historyClient.syncConversation(conversationID)

        let capturedRequests = await recorder.requests()
        XCTAssertEqual(capturedRequests.count, 1)
        let capturedMessages = capturedRequests.first?.messages ?? []
        XCTAssertEqual(capturedMessages.count, 1)
        XCTAssertEqual(capturedMessages.first, latestMessage)

        try await historyStateClient.saveCursor(
            HistorySyncCursor(
                lastUpdatedAt: latestMessage.updatedAt,
                lastMessageID: latestMessage.id
            ),
            for: conversationID
        )

        await historyClient.syncConversation(conversationID)

        let allCaptured = await recorder.requests()
        XCTAssertEqual(allCaptured.count, 2)
        XCTAssertEqual(allCaptured.last?.messages.count, 0)
    }

    func testSyncResponseAcknowledgesMatchingPendingTemps() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let historyStateClient = HistorySyncStateClient(historyStateRepo: storage.historyState)
        let conversationID = UUID()
        let providerID = UUID()
        let now = Date()

        let provider = ProviderSnapshot(
            id: providerID,
            capability: .history,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://history.example"
        )
        let sessionState = SessionState(
            capability: .history,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            revision: 1,
            lastTransitionAt: now,
            failure: nil
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                capability == .history ? sessionState : nil
            },
            observe: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { body in
                await body(HistorySession(mode: .dedicated))
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let storageClient = StorageClient.live(storage: storage)

        let tempMessageID = UUID()
        let tempMessage = TempMessageSnapshot(
            id: tempMessageID,
            conversationId: conversationID,
            role: .user,
            text: "Pending",
            createdAt: now.addingTimeInterval(-2),
            updatedAt: now.addingTimeInterval(-2),
            isAcknowledged: false
        )
        try await storageClient.tempHistory.createMessage(tempMessage)

        let responseMessage = MessageSnapshot(
            id: tempMessageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "Durable",
            createdAt: now,
            updatedAt: now
        )

        var realtime = ChatRealtimeClient.testValue
        realtime.connectionState = { @MainActor in .connected }
        realtime.waitUntilConnected = { _ in true }
        realtime.emitWithAck = { request, _, _, _ in
            guard let syncRequest = request as? HistorySyncRequestEvent else {
                XCTFail("Unexpected event type: \(type(of: request))")
                return request
            }
            return HistorySyncResponseEvent(
                request_id: syncRequest.request_id,
                conversation_id: conversationID,
                cursor: HistorySyncCursor(lastUpdatedAt: now, lastMessageID: responseMessage.id),
                messages: [responseMessage]
            )
        }

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = storageClient
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.chatRealtime = realtime
            $0.sessionPolicy = SessionPolicy(requestTimeout: .milliseconds(100))
        } operation: {
            HistoryClient.live(logger: Logger(label: "Test.HistoryClient"))
        }

        await historyClient.syncConversation(conversationID)

        let pendingAfterSync = try await storageClient.tempHistory.pendingMessages(conversationID)
        XCTAssertTrue(pendingAfterSync.isEmpty)
    }
}

private actor HistoryEventRecorder {
    private var storage: [HistoryObservationEvent] = []

    func append(_ event: HistoryObservationEvent) {
        storage.append(event)
    }

    func events() -> [HistoryObservationEvent] {
        storage
    }
}

private actor HistorySyncRequestRecorder {
    private var storage: [HistorySyncRequestEvent] = []

    func capture(_ request: HistorySyncRequestEvent) {
        storage.append(request)
    }

    func requests() -> [HistorySyncRequestEvent] {
        storage
    }
}

// History sync dispatcher has been inlined into HistoryClient; no explicit test double required.
