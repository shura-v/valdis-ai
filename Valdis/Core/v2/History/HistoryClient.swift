import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

enum HistoryObservationEvent: Equatable, Sendable {
    case willHydrate
    case didHydrate
    case event(HistorySyncEvent)
    case failed(HistorySyncError)
    case completed
}

struct HistoryClient: Sendable {
    var syncConversation: @Sendable (_ conversationID: UUID) async -> Void
    var observeConversation: @Sendable (_ conversationID: UUID) -> AsyncStream<HistoryObservationEvent>
}

extension HistoryClient {
    static let unimplemented = Self(
        syncConversation: { _ in
            XCTFail("HistoryClient.syncConversation is unimplemented")
        },
        observeConversation: { _ in
            AsyncStream { continuation in
                XCTFail("HistoryClient.observeConversation is unimplemented")
                continuation.finish()
            }
        }
    )

    static let noop = Self(
        syncConversation: { _ in },
        observeConversation: { _ in AsyncStream { $0.finish() } }
    )

    static func live(
        logger: Logger = Logger(label: "HistoryClient")
    ) -> Self {
        let actor = HistoryClientActor(logger: logger)
        return Self(
            syncConversation: { conversationID in
                await actor.syncConversation(conversationID)
            },
            observeConversation: { conversationID in
                AsyncStream { continuation in
                    Task { await actor.startObservation(conversationID: conversationID, continuation: continuation) }
                }
            }
        )
    }
}

private enum HistoryClientKey: DependencyKey {
    static let liveValue: HistoryClient = .live()
    static let testValue: HistoryClient = .noop
    static let previewValue: HistoryClient = .live()
}

extension DependencyValues {
    var history: HistoryClient {
        get { self[HistoryClientKey.self] }
        set { self[HistoryClientKey.self] = newValue }
    }
}

private actor HistoryClientActor {
    private struct Observation {
        var continuation: AsyncStream<HistoryObservationEvent>.Continuation
        var task: Task<Void, Never>?
    }

    private let logger: Logger
    private var observations: [UUID: Observation] = [:]

    init(logger: Logger) {
        self.logger = logger
    }

    func syncConversation(_ conversationID: UUID) async {
        logger.debug("history_sync_requested", metadata: ["conversation_id": .string(conversationID.uuidString.lowercased())])
        // Phase 1 – синк откладываем до реализации Phase 2.
    }

}

private extension HistoryClientActor {
    func startObservation(
        conversationID: UUID,
        continuation: AsyncStream<HistoryObservationEvent>.Continuation
    ) async {
        stopObservation(conversationID: conversationID)

        var observation = Observation(continuation: continuation, task: nil)
        observation.task = Task { [weakContinuation = continuation] in
            weakContinuation.yield(.willHydrate)
            try? await Task.sleep(nanoseconds: 10_000_000) // Позволяем UI отреагировать асинхронно.
            weakContinuation.yield(.didHydrate)
            weakContinuation.finish()
        }

        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopObservation(conversationID: conversationID) }
        }

        observations[conversationID] = observation
    }

    func stopObservation(conversationID: UUID) {
        guard let observation = observations.removeValue(forKey: conversationID) else { return }
        observation.task?.cancel()
    }
}
