import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import XCTest
@testable import Valdis

@MainActor
final class ChatShellPrototypeTests: XCTestCase {
    private let logRecorder = TestLogRecorder()
    private func makeReducer() -> ChatShellPrototype {
        let recorder = logRecorder
        return ChatShellPrototype(
            logger: Logger(label: "Test.ChatShellPrototype") { _ in
                ChatShellTestLogHandler(recorder: recorder)
            }
        )
    }

    override func setUp() {
        super.setUp()
        logRecorder.reset()
    }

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
            makeReducer()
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
            var projection = state.historyProjection
            projection.apply([.cursorAdvanced(hydrateCursor)])
            state.historyProjection = projection
        }

        await provider.send(event: .cursorAdvanced(streamCursor))

        await store.receive(.historyEvent(.cursorAdvanced(streamCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.pendingCursor = streamCursor
        }

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
            state.pendingCursor = streamCursor
        }

        var persistedCursor = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedCursor, hydrateCursor)

        await store.send(.historyHydrateResponse(.success([.cursorAdvanced(streamCursor)]))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.historyCursor = streamCursor
            state.pendingCursor = nil
        }

        persistedCursor = await historyClient.loadCursor(for: conversationID)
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
            makeReducer()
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

    func testHistoryStreamFailureCompletesAndIgnoresSubsequentEvents() async {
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
            makeReducer()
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

        let failure = HistorySyncError(
            message: "stream-failure",
            details: ["source": "test"]
        )

        await provider.send(event: .failure(failure))

        await store.receive(.historyEvent(.failure(failure))) { state in
            state.historyEvents.append(.failure(failure))
            state.historyError = failure
            state.isHistoryStreaming = false
        }

        await store.receive(.historyStreamCompleted)

        XCTAssertFalse(store.state.isHistoryStreaming)

        let ignoredConversation = ConversationSnapshot(
            id: UUID(),
            title: "ignored",
            createdAt: Date(timeIntervalSince1970: 1_234),
            lastActivityAt: Date(timeIntervalSince1970: 1_235),
            state: .idle,
            isDeleted: false
        )

        await provider.send(event: .mutation(.upsertConversation(ignoredConversation)))
        await Task.yield()

        XCTAssertEqual(store.state.historyEvents, [.failure(failure)])
        XCTAssertTrue(store.state.historyProjection.conversations.isEmpty)

        await provider.finish()
        await Task.yield()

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
            makeReducer()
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
            state.pendingCursor = streamCursor
        }

        await Task.yield()
        await Task.yield()

        let persistedAfterStream = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedAfterStream, HistorySyncCursor())

        await store.send(.historyHydrateResponse(.success([.cursorAdvanced(streamCursor)]))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.historyCursor = streamCursor
            state.pendingCursor = nil
        }

        let persistedAfterConfirmation = await historyClient.loadCursor(for: conversationID)
        XCTAssertEqual(persistedAfterConfirmation, streamCursor)

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testHydrateDropsDuplicateCursorEventsAndPersistsGreatestPair() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let message = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "payload",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100)
        )

        let highIdentifier = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        let lowIdentifier = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

        let highCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 2_500_000_000),
            lastMessageID: highIdentifier
        )
        let lowCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 2_500_000_000),
            lastMessageID: lowIdentifier
        )

        let hydrateEvents: [HistorySyncEvent] = [
            .mutation(.upsertMessage(message)),
            .cursorAdvanced(highCursor),
            .cursorAdvanced(lowCursor),
            .cursorAdvanced(lowCursor)
        ]

        let provider = TestHistoryProvider(hydrateResult: hydrateEvents)
        let clock = TestClock()
        let historyClient = TestHistorySyncStateClient(clock: clock)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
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
                .mutation(.upsertMessage(message)),
                .cursorAdvanced(highCursor)
            ]
            state.historyCursor = highCursor
            var projection = state.historyProjection
            projection.apply(state.historyEvents)
            state.historyProjection = projection
        }

        await Task.yield()
        await clock.advance(by: .seconds(1))

        let saveCalls = await historyClient.recordedSaveCalls()
        XCTAssertEqual(saveCalls.count, 1)
        let recordedSave = saveCalls.first
        XCTAssertEqual(recordedSave?.conversationID, conversationID)
        XCTAssertEqual(recordedSave?.cursor, highCursor)

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testStreamDuplicateCursorEventsAreIgnored() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let provider = TestHistoryProvider(hydrateResult: [])
        let clock = TestClock()
        let historyClient = TestHistorySyncStateClient(clock: clock)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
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

        let cursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 3_500_000_000),
            lastMessageID: UUID()
        )

        await provider.send(event: .cursorAdvanced(cursor))

        await store.receive(.historyEvent(.cursorAdvanced(cursor))) { state in
            state.historyEvents.append(.cursorAdvanced(cursor))
            state.pendingCursor = cursor
        }

        await Task.yield()
        await clock.advance(by: .seconds(1))

        let firstSaveCalls = await historyClient.recordedSaveCalls()
        XCTAssertTrue(firstSaveCalls.isEmpty)

        logRecorder.reset()

        await provider.send(event: .cursorAdvanced(cursor))

        await store.receive(.historyEvent(.cursorAdvanced(cursor)))

        await Task.yield()

        let saveCalls = await historyClient.recordedSaveCalls()
        XCTAssertTrue(saveCalls.isEmpty)

        let events = store.state.historyEvents
        XCTAssertEqual(events, [.cursorAdvanced(cursor)])
        XCTAssertEqual(store.state.pendingCursor, cursor)

        let logRecords = logRecorder.drain()
        XCTAssertTrue(
            logRecords.contains(where: { record in
                record.message == "live_cursor_ignored" &&
                record.metadata["reason"] == .string("at_or_before_pending")
            })
        )

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testStreamLowerCursorIsIgnoredAndLogged() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let confirmedCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 4_200_000_000),
            lastMessageID: UUID()
        )

        let provider = TestHistoryProvider(hydrateResult: [.cursorAdvanced(confirmedCursor)])
        let clock = TestClock()
        let historyClient = TestHistorySyncStateClient(clock: clock)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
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

        await store.receive(.historyHydrateResponse(.success([.cursorAdvanced(confirmedCursor)]))) { state in
            state.historyEvents = [.cursorAdvanced(confirmedCursor)]
            state.historyCursor = confirmedCursor
        }

        await Task.yield()
        await clock.advance(by: .seconds(1))

        let lowerCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 4_100_000_000),
            lastMessageID: UUID()
        )

        await provider.send(event: .cursorAdvanced(lowerCursor))

        await store.receive(.historyEvent(.cursorAdvanced(lowerCursor)))

        XCTAssertEqual(store.state.historyEvents, [.cursorAdvanced(confirmedCursor)])
        XCTAssertNil(store.state.pendingCursor)
        XCTAssertEqual(store.state.historyCursor, confirmedCursor)

        let records = logRecorder.drain()
        XCTAssertTrue(
            records.contains(where: { record in
                record.message == "live_cursor_ignored" &&
                record.metadata["reason"] == .string("at_or_before_confirmed")
            })
        )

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
            makeReducer()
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
            makeReducer()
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
            var projection = state.historyProjection
            projection.apply(state.historyEvents)
            state.historyProjection = projection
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

    func testHydrateCompletesBeforeStorageMutations() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let provider = TestHistoryProvider(hydrateResult: [])
        let clock = TestClock()
        let historyClient = TestHistorySyncStateClient(clock: clock)

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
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

        let savesBeforeHydrate = await historyClient.recordedSaveCalls()
        XCTAssertTrue(savesBeforeHydrate.isEmpty)

        await store.receive(.historyHydrateResponse(.success([])))

        let savesAfterHydrate = await historyClient.recordedSaveCalls()
        XCTAssertTrue(savesAfterHydrate.isEmpty)

        let streamCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 3_000_000_000),
            lastMessageID: UUID()
        )

        await provider.send(event: .cursorAdvanced(streamCursor))

        await store.receive(.historyEvent(.cursorAdvanced(streamCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.pendingCursor = streamCursor
        }

        await Task.yield()
        await clock.advance(by: .seconds(1))

        let savesAfterStream = await historyClient.recordedSaveCalls()
        XCTAssertTrue(savesAfterStream.isEmpty)

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testReattachSameConversationCancelsHistoryEffects() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let firstProvider = TestHistoryProvider(hydrateResult: [])
        let secondProvider = TestHistoryProvider(hydrateResult: [])
        let clock = TestClock()
        let historyClient = TestHistorySyncStateClient(clock: clock)
        let providerPool = HistoryProviderPool(providers: [firstProvider, secondProvider])
        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                do {
                    return try await providerPool.next()
                } catch {
                    XCTFail("Missing provider instance")
                    return firstProvider
                }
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

        let streamCursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 4_000_000_000),
            lastMessageID: UUID()
        )

        await firstProvider.send(event: .cursorAdvanced(streamCursor))

        await store.receive(.historyEvent(.cursorAdvanced(streamCursor))) { state in
            state.historyEvents.append(.cursorAdvanced(streamCursor))
            state.pendingCursor = streamCursor
        }

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await Task.yield()
        await clock.advance(by: .seconds(1))

        let saveCalls = await historyClient.recordedSaveCalls()
        XCTAssertTrue(saveCalls.isEmpty)

        let cancelledSaves = await historyClient.recordedCancelledSaves()
        XCTAssertTrue(cancelledSaves.isEmpty)

        let completedSaves = await historyClient.recordedCompletedSaves()
        XCTAssertTrue(completedSaves.isEmpty)

        let firstTermination = await firstProvider.recordedTermination()
        XCTAssertEqual(firstTermination, .cancelled)

        await store.receive(.historyCursorLoaded(HistorySyncCursor()))
        await store.receive(.historyHydrateResponse(.success([])))

        await secondProvider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testHistoryProjectionSortsAndDeduplicatesHydrateEvents() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)

        let olderConversation = ConversationSnapshot(
            id: UUID(),
            title: "older",
            createdAt: Date(timeIntervalSince1970: 100),
            lastActivityAt: Date(timeIntervalSince1970: 200),
            state: .idle,
            isDeleted: false
        )
        let newerConversation = ConversationSnapshot(
            id: UUID(),
            title: "newer",
            createdAt: Date(timeIntervalSince1970: 150),
            lastActivityAt: Date(timeIntervalSince1970: 350),
            state: .sending,
            isDeleted: false
        )
        let newerConversationUpdated = ConversationSnapshot(
            id: newerConversation.id,
            title: "newer-updated",
            createdAt: newerConversation.createdAt,
            lastActivityAt: Date(timeIntervalSince1970: 450),
            state: .streaming,
            isDeleted: false
        )

        let earliestMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "first",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 150)
        )
        let tieBreakerUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "user",
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 250)
        )
        let tieBreakerAssistant = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "assistant",
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 260)
        )
        let tieBreakerAssistantUpdated = MessageSnapshot(
            id: tieBreakerAssistant.id,
            conversationId: conversationID,
            seq: tieBreakerAssistant.seq,
            role: tieBreakerAssistant.role,
            text: "assistant-updated",
            createdAt: tieBreakerAssistant.createdAt,
            updatedAt: Date(timeIntervalSince1970: 300)
        )

        let cursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 500),
            lastMessageID: tieBreakerAssistant.id
        )

        let hydrateEvents: [HistorySyncEvent] = [
            .mutation(.upsertConversation(olderConversation)),
            .mutation(.upsertMessage(tieBreakerAssistant)),
            .mutation(.upsertConversation(newerConversation)),
            .mutation(.upsertMessage(earliestMessage)),
            .mutation(.upsertMessage(tieBreakerUser)),
            .mutation(.upsertMessage(tieBreakerAssistantUpdated)),
            .mutation(.upsertConversation(newerConversationUpdated)),
            .cursorAdvanced(cursor)
        ]

        let orderedEvents = hydrateEvents.sortedForHydration()
        let provider = TestHistoryProvider(hydrateResult: hydrateEvents)
        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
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

        await store.receive(.historyHydrateResponse(.success(hydrateEvents))) { state in
            state.historyEvents = orderedEvents
            state.historyCursor = cursor
            var projection = state.historyProjection
            projection.apply(orderedEvents)
            state.historyProjection = projection
        }

        let projection = store.state.historyProjection
        XCTAssertEqual(projection.conversations.map(\.id), [newerConversationUpdated.id, olderConversation.id])

        let messages = projection.messages(for: conversationID)
        XCTAssertEqual(messages.map(\.id), [earliestMessage.id, tieBreakerUser.id, tieBreakerAssistant.id])
        XCTAssertEqual(messages.last?.text, "assistant-updated")
        XCTAssertEqual(Set(messages.map(\.id)).count, messages.count)

        await provider.finish()

        await store.receive(.historyStreamCompleted) { state in
            state.isHistoryStreaming = false
        }

        await store.finish()
    }

    func testHistoryProjectionRemainsStableAcrossReattach() async throws {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)

        let conversation = ConversationSnapshot(
            id: conversationID,
            title: "title",
            createdAt: Date(timeIntervalSince1970: 100),
            lastActivityAt: Date(timeIntervalSince1970: 200),
            state: .idle,
            isDeleted: false
        )
        let message = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "payload",
            createdAt: Date(timeIntervalSince1970: 150),
            updatedAt: Date(timeIntervalSince1970: 175)
        )
        let cursor = HistorySyncCursor(
            lastUpdatedAt: Date(timeIntervalSince1970: 250),
            lastMessageID: message.id
        )

        let hydrateEventsFirst: [HistorySyncEvent] = [
            .mutation(.upsertMessage(message)),
            .mutation(.upsertConversation(conversation)),
            .cursorAdvanced(cursor)
        ]
        let hydrateEventsSecond: [HistorySyncEvent] = [
            .mutation(.upsertConversation(conversation)),
            .mutation(.upsertMessage(message)),
            .cursorAdvanced(cursor)
        ]

        let firstProvider = TestHistoryProvider(hydrateResult: hydrateEventsFirst)
        let secondProvider = TestHistoryProvider(hydrateResult: hydrateEventsSecond)
        let providerPool = HistoryProviderPool(providers: [firstProvider, secondProvider])

        let historyClient = HistorySyncStateClient(
            configuration: HistorySyncStateClient.Configuration(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
            )
        )

        let store = TestStore(initialState: ChatShellPrototype.State()) {
            makeReducer()
        } withDependencies: { dependencies in
            dependencies.historySyncStateClient = historyClient
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in
                try await providerPool.next()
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

        await store.receive(.historyHydrateResponse(.success(hydrateEventsFirst))) { state in
            let ordered = hydrateEventsFirst.sortedForHydration()
            state.historyEvents = ordered
            state.historyCursor = cursor
            var projection = state.historyProjection
            projection.apply(ordered)
            state.historyProjection = projection
        }

        let initialProjection = store.state.historyProjection

        await store.send(.attach(conversationID: conversationID, descriptor: descriptor)) { state in
            state.conversationID = conversationID
            state.historyCursor = HistorySyncCursor()
            state.historyEvents = []
            state.historyError = nil
            state.isHistoryAttached = true
            state.isHistoryStreaming = true
        }

        await store.receive(.historyCursorLoaded(cursor)) { state in
            state.historyCursor = cursor
        }

        await store.receive(.historyHydrateResponse(.success(hydrateEventsSecond))) { state in
            let ordered = hydrateEventsSecond.sortedForHydration()
            let previousCursor = state.historyCursor
            let filteredEvents: [HistorySyncEvent] = ordered.filter { event in
                guard case let .cursorAdvanced(eventCursor) = event else {
                    return true
                }
                return previousCursor.isLexicographicallyBefore(eventCursor)
            }

            state.historyEvents = filteredEvents
            state.historyCursor = cursor
            var projection = state.historyProjection
            projection.apply(filteredEvents)
            state.historyProjection = projection
        }

        XCTAssertEqual(store.state.historyProjection, initialProjection)

        await secondProvider.finish()

        await store.receive(.historyStreamCompleted) { state in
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

private actor TestHistorySyncStateClient: HistorySyncStateClientType {
    private let clock: TestClock<Duration>
    private var saves: [(cursor: HistorySyncCursor, conversationID: UUID)] = []
    private var cancelled: [UUID] = []
    private var completed: [UUID] = []

    init(clock: TestClock<Duration>) {
        self.clock = clock
    }

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return HistorySyncCursor()
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        saves.append((cursor, conversationID))
        do {
            try await clock.sleep(for: .seconds(1))
            completed.append(conversationID)
        } catch {
            if error is CancellationError {
                cancelled.append(conversationID)
            }
            throw error
        }
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {}

    func recordedSaveCalls() async -> [(cursor: HistorySyncCursor, conversationID: UUID)] {
        saves
    }

    func recordedCancelledSaves() async -> [UUID] {
        cancelled
    }

    func recordedCompletedSaves() async -> [UUID] {
        completed
    }
}

private final class TestLogRecorder: @unchecked Sendable {
    private var records: [LogRecord]
    private let lock: NSLock

    init(records: [LogRecord] = [], lock: NSLock = NSLock()) {
        self.records = records
        self.lock = lock
    }

    func append(_ record: LogRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        records.removeAll()
        lock.unlock()
    }

    func drain() -> [LogRecord] {
        lock.lock()
        let current = records
        records.removeAll()
        lock.unlock()
        return current
    }
}

private struct LogRecord {
    var level: Logger.Level
    var message: String
    var metadata: Logger.Metadata
}

private struct ChatShellTestLogHandler: LogHandler {
    var metadata: Logger.Metadata
    var logLevel: Logger.Level
    private let recorder: TestLogRecorder

    init(
        metadata: Logger.Metadata = [:],
        logLevel: Logger.Level = .trace,
        recorder: TestLogRecorder
    ) {
        self.metadata = metadata
        self.logLevel = logLevel
        self.recorder = recorder
    }

    subscript(metadataKey metadataKey: String) -> Logger.Metadata.Value? {
        get { metadata[metadataKey] }
        set { metadata[metadataKey] = newValue }
    }

    func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        _ = (source, file, function, line)
        var combined = self.metadata
        if let metadata {
            combined.merge(metadata) { _, new in new }
        }
        let record = LogRecord(level: level, message: message.description, metadata: combined)
        recorder.append(record)
    }
}

private actor HistoryProviderPool {
    private var providers: [TestHistoryProvider]

    init(providers: [TestHistoryProvider]) {
        self.providers = providers
    }

    func next() throws -> TestHistoryProvider {
        guard providers.isEmpty == false else {
            throw HistoryProviderPoolError.exhausted
        }
        return providers.removeFirst()
    }
}

private enum HistoryProviderPoolError: Error {
    case exhausted
}
