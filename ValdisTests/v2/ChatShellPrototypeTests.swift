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
