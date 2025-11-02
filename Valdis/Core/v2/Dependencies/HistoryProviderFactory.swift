import Dependencies
import Foundation
import XCTestDynamicOverlay

struct HistoryProviderFactory: Sendable {
    var make: @Sendable (_ conversationID: UUID, _ descriptor: ProviderDescriptor) async throws -> any HistoryProvider
}

extension HistoryProviderFactory {
    static var unimplemented: Self {
        Self { _, _ in
            XCTFail("HistoryProviderFactory.make is unimplemented")
            throw HistoryProviderFactoryError.unimplemented
        }
    }

    static func live(
        storageClient: StorageClient,
        chatRealtime: ChatRealtimeClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator,
        dispatcher: HistorySyncRequestDispatcher? = nil,
        isLocalRealtimeServerEnabled: @escaping @Sendable () async -> Bool = { false }
    ) -> Self {
        let requestDispatcher = dispatcher ?? HistorySyncRequestDispatcher.live(
            realtime: chatRealtime,
            conversations: storageClient.conversations,
            tempHistory: storageClient.tempHistory,
            sessionPolicy: sessionPolicy,
            uuid: uuid
        )

        return Self { conversationID, descriptor in
            if descriptor.conversationAuthority.isServerBacked {
                if await isLocalRealtimeServerEnabled() {
                    throw HistoryProviderFactoryError.localRealtimeServerActive
                }
                return ServerBackedHistoryProvider(
                    storageClient: storageClient,
                    hydrate: { cursor in
                        let response = try await requestDispatcher.sync(
                            descriptor: descriptor,
                            conversationID: conversationID,
                            cursor: cursor
                        )
                        return [try RealtimeEventEnvelope(response)]
                    },
                    sessionEvents: {
                        HistoryRealtimeSessionStream.make(
                            chatRealtime: chatRealtime
                        )
                    }
                )
            }

            return LocalHistoryProvider(storageClient: storageClient)
        }
    }
}

enum HistoryProviderFactoryError: Error, Sendable, LocalizedError {
    case unimplemented
    case localRealtimeServerActive

    var errorDescription: String? {
        switch self {
        case .unimplemented:
            return "History provider factory is unimplemented"
        case .localRealtimeServerActive:
            return "Disable the local realtime server to use server-backed history."
        }
    }
}

private enum HistoryProviderFactoryKey: DependencyKey {
    static let liveValue: HistoryProviderFactory = .unimplemented
    static let testValue: HistoryProviderFactory = .unimplemented
    static let previewValue: HistoryProviderFactory = .unimplemented
}

extension DependencyValues {
    var historyProviderFactory: HistoryProviderFactory {
        get { self[HistoryProviderFactoryKey.self] }
        set { self[HistoryProviderFactoryKey.self] = newValue }
    }
}

private enum HistoryRealtimeSessionStream {
    static func make(
        chatRealtime: ChatRealtimeClient
    ) -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            let eventsTask = Task {
                let stream = await MainActor.run { chatRealtime.events() }
                for await event in stream {
                    guard Task.isCancelled == false else { break }
                    guard let envelope = try? RealtimeEventEnvelope(event) else { continue }
                    continuation.yield(.message(envelope))
                }
                continuation.finish()
            }

            let openedTask = Task {
                let opened = await MainActor.run { chatRealtime.opened() }
                for await _ in opened {
                    guard Task.isCancelled == false else { break }
                    continuation.yield(.connected)
                }
            }

            let closedTask = Task {
                let closed = await MainActor.run { chatRealtime.closed() }
                for await _ in closed {
                    guard Task.isCancelled == false else { break }
                    let disconnection = RealtimeSessionDisconnection(
                        reason: "socket_closed",
                        willRetry: true
                    )
                    continuation.yield(.disconnected(disconnection))
                }
            }

            continuation.onTermination = { _ in
                eventsTask.cancel()
                openedTask.cancel()
                closedTask.cancel()
            }

        }
    }
}
