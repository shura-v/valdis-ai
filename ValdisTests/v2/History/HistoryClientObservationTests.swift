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

        let historySyncDispatcher = TestHistorySyncDispatcher(
            syncHandler: { _, _ in
                XCTFail("sync should not be invoked during hydration test")
                throw CancellationError()
            }
        )

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = StorageClient.live(storage: storage)
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.historySyncDispatcher = historySyncDispatcher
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

        let historySyncDispatcher = TestHistorySyncDispatcher { conversation, _ in
            XCTAssertEqual(conversation, conversationID)
            return HistorySyncResponseEvent(
                request_id: UUID(),
                conversation_id: conversationID,
                cursor: responseCursor,
                messages: [responseMessage]
            )
        }

        let historyClient = withDependencies {
            $0.capabilitySessions = capabilitySessions
            $0.historySyncStateClient = historyStateClient
            $0.storageClient = StorageClient.live(storage: storage)
            $0.messages = MessagesClient.live(repo: storage.messages)
            $0.historySyncDispatcher = historySyncDispatcher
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

private struct TestHistorySyncDispatcher: HistorySyncDispatching {
    var syncHandler: @Sendable (UUID, HistorySyncCursor) async throws -> HistorySyncResponseEvent
    var waitHandler: @Sendable (UUID) async -> Void = { _ in }
    var cancelHandler: @Sendable (UUID) async -> Void = { _ in }

    init(
        syncHandler: @escaping @Sendable (UUID, HistorySyncCursor) async throws -> HistorySyncResponseEvent
    ) {
        self.syncHandler = syncHandler
    }

    func sync(
        conversationID: UUID,
        cursor: HistorySyncCursor
    ) async throws -> HistorySyncResponseEvent {
        try await syncHandler(conversationID, cursor)
    }

    func waitUntilSyncFinished(for conversationID: UUID) async {
        await waitHandler(conversationID)
    }

    func cancelSync(for conversationID: UUID) async {
        await cancelHandler(conversationID)
    }
}
