import ComposableArchitecture
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatShellPrototypeTests: XCTestCase {
    func testAttachHydratesAndSubscribesBeforeStreaming() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let hydrateCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastMessageID: UUID()
        )
        let streamCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastMessageID: UUID()
        )

        let provider = TestHistoryProvider(hydrateResult: [.cursorAdvanced(hydrateCursor)])
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                provider
            }
        }

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))

        await store.receive(
            .historyHydrateResponse(.success([.cursorAdvanced(hydrateCursor)]))
        ) { state in
            state.historyEvents = [.cursorAdvanced(hydrateCursor)]
            state.historyCursor = hydrateCursor
        }

        await provider.send(event: .cursorAdvanced(streamCursor))

        await store.receive(.historyEvent(.cursorAdvanced(streamCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.historyCursor = streamCursor
        }

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        let persistedCursor = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedCursor, streamCursor)

        let calls = await provider.recordedCalls()
        XCTAssertEqual(calls, ["hydrate", "events"])

        await store.finish()
    }

    func testDetachCancelsHistoryStream() async {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let provider = TestHistoryProvider(hydrateResult: [])
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                provider
            }
        }

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))
        await store.receive(.historyHydrateResponse(.success([])))

        await store.send(.detach) { state in
            state.conversationID = nil
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = false
            state.isHistoryStreaming = false
        }

        let termination = await provider.recordedTermination()
        XCTAssertEqual(termination, .cancelled)

        await store.finish()
    }

    func testCursorPersistenceWaitsForRemoteConfirmation() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let provider = TestHistoryProvider(hydrateResult: [])
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                provider
            }
        }

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))
        await store.receive(.historyHydrateResponse(.success([])))

        let persistedAfterHydrate = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedAfterHydrate, HistorySyncCursor())

        let streamCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 2_000_000_000),
            lastMessageID: UUID()
        )

        await provider.send(event: .cursorAdvanced(streamCursor))

        await store.receive(.historyEvent(.cursorAdvanced(streamCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.historyCursor = streamCursor
        }

        await Task.yield()
        await Task.yield()

        let persistedAfterStream = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedAfterStream, streamCursor)

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testReattachCancelsPreviousHistoryStream() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let providerA = TestHistoryProvider(hydrateResult: [])
        let providerB = TestHistoryProvider(hydrateResult: [])
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        enum HistoryFactoryError: Error, Sendable { case missing }

        let providerMap: [UUID: TestHistoryProvider] = [
            conversationA: providerA,
            conversationB: providerB
        ]

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { conversationID, _ in
                guard let provider = providerMap[conversationID] else {
                    throw HistoryFactoryError.missing
                }
                return provider
            }
        }

        await store.send(.attach(conversationID: conversationA, descriptor: descriptor)) { state in
            state.conversationID = conversationA
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))
        await store.receive(.historyHydrateResponse(.success([])))

        let initialCalls = await providerA.recordedCalls()
        XCTAssertEqual(initialCalls, ["hydrate", "events"])

        await store.send(.attach(conversationID: conversationB, descriptor: descriptor)) { state in
            state.conversationID = conversationB
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await Task.yield()
        await Task.yield()

        let termination = await providerA.recordedTermination()
        XCTAssertEqual(termination, .cancelled)

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))
        await store.receive(.historyHydrateResponse(.success([])))

        let replacementCalls = await providerB.recordedCalls()
        XCTAssertEqual(replacementCalls, ["hydrate", "events"])

        await providerB.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testHydrateEventsAreOrderedByTimestamps() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)

        let olderConversation = ConversationSnapshot(
            id: UUID(),
            title: "older",
            createdAt: Date(timeIntervalSince1970: 100),
            lastActivityAt: Date(timeIntervalSince1970: 150),
            state: .idle,
            isDeleted: false
        )
        let newerConversation = ConversationSnapshot(
            id: UUID(),
            title: "newer",
            createdAt: Date(timeIntervalSince1970: 200),
            lastActivityAt: Date(timeIntervalSince1970: 250),
            state: .idle,
            isDeleted: false
        )

        let conversationCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 300),
            lastMessageID: nil
        )

        let messageLater = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "later",
            createdAt: Date(timeIntervalSince1970: 400),
            updatedAt: Date(timeIntervalSince1970: 400)
        )
        let messageEarlier = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "earlier",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let messageSameTimeUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "user",
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let messageSameTimeAssistant = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "assistant",
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 200)
        )

        let hydrateEvents: [HistorySyncEvent] = [
            .mutation(.upsertMessage(messageLater)),
            .mutation(.upsertConversation(olderConversation)),
            .mutation(.upsertMessage(messageSameTimeAssistant)),
            .mutation(.upsertConversation(newerConversation)),
            .mutation(.upsertMessage(messageEarlier)),
            .mutation(.upsertMessage(messageSameTimeUser)),
            .cursorAdvanced(conversationCursor)
        ]

        let provider = TestHistoryProvider(hydrateResult: hydrateEvents)
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            ChatShellPrototype()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                provider
            }
        }

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))

        await store.receive(
            .historyHydrateResponse(.success(hydrateEvents))
        ) { state in
            state.historyEvents = [
                .mutation(.upsertMessage(messageEarlier)),
                .mutation(.upsertConversation(newerConversation)),
                .mutation(.upsertMessage(messageSameTimeUser)),
                .mutation(.upsertConversation(olderConversation)),
                .mutation(.upsertMessage(messageSameTimeAssistant)),
                .mutation(.upsertMessage(messageLater)),
                .cursorAdvanced(conversationCursor)
            ]
            state.historyCursor = conversationCursor
        }

        await store.send(.detach) { state in
            state.conversationID = nil
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = false
            state.isHistoryStreaming = false
        }

        await store.finish()
    }
}

private actor TestHistoryProvider: HistoryProvider {
    private let hydrateResult: [HistorySyncEvent]
    private let stream: AsyncStream<HistorySyncEvent>
    private let continuation: AsyncStream<HistorySyncEvent>.Continuation
    private(set) var calls: [String] = []
    private var termination: AsyncStream<HistorySyncEvent>.Continuation.Termination?

    init(hydrateResult: [HistorySyncEvent]) {
        self.hydrateResult = hydrateResult
        let streamPair = AsyncStream<HistorySyncEvent>.makeStream()
        stream = streamPair.stream
        continuation = streamPair.continuation
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        calls.append("hydrate")
        return hydrateResult
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        calls.append("events")
        continuation.onTermination = { [weak self] termination in
            guard let self else { return }
            Task<Void, Never> { await self.recordTermination(termination) }
        }
        return stream
    }

    func send(event: HistorySyncEvent) async {
        continuation.yield(event)
    }

    func finish() async {
        continuation.finish()
    }

    func recordedCalls() async -> [String] {
        calls
    }

    private func recordTermination(_ termination: AsyncStream<HistorySyncEvent>.Continuation.Termination?) async {
        self.termination = termination
    }

    func recordedTermination() async -> AsyncStream<HistorySyncEvent>.Continuation.Termination? {
        termination
    }
}
