import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct SetupHealthAggregatorClient: Sendable {
    var start: @Sendable () async -> Void
    var stop: @Sendable () async -> Void
    var subscribe: @Sendable () async -> AsyncStream<SetupHealthAggregator.Snapshot>
    var current: @Sendable () async -> SetupHealthAggregator.Snapshot
}

extension SetupHealthAggregatorClient {
    static func live(
        setupSessions: SetupSessionsClient,
        capabilityStore: StoreOf<CapabilityStore>,
        capabilityEvents: CapabilityEvents
    ) -> Self {
        let aggregator = SetupHealthAggregator(
            setupSessions: setupSessions,
            capabilityStore: capabilityStore,
            capabilityEvents: capabilityEvents
        )
        return Self(
            start: {
                await aggregator.start()
            },
            stop: {
                await aggregator.stop()
            },
            subscribe: {
                await aggregator.subscribe()
            },
            current: {
                await aggregator.currentSnapshot()
            }
        )
    }

    static func test(
        start: @escaping @Sendable () async -> Void = {},
        stop: @escaping @Sendable () async -> Void = {},
        subscribe: @escaping @Sendable () async -> AsyncStream<SetupHealthAggregator.Snapshot> = {
            AsyncStream { $0.finish() }
        },
        current: @escaping @Sendable () async -> SetupHealthAggregator.Snapshot = {
            SetupHealthAggregator.Snapshot(channels: [:])
        }
    ) -> Self {
        Self(
            start: start,
            stop: stop,
            subscribe: subscribe,
            current: current
        )
    }

    static let unimplemented = Self(
        start: {
            XCTFail("SetupHealthAggregatorClient.start is unimplemented")
        },
        stop: {
            XCTFail("SetupHealthAggregatorClient.stop is unimplemented")
        },
        subscribe: {
            XCTFail("SetupHealthAggregatorClient.subscribe is unimplemented")
            return AsyncStream { $0.finish() }
        },
        current: {
            XCTFail("SetupHealthAggregatorClient.current is unimplemented")
            return SetupHealthAggregator.Snapshot(channels: [:])
        }
    )
}

private enum SetupHealthAggregatorClientKey: DependencyKey {
    static let liveValue = SetupHealthAggregatorClient.unimplemented
    static let testValue = SetupHealthAggregatorClient.unimplemented
    static let previewValue = SetupHealthAggregatorClient.unimplemented
}

extension DependencyValues {
    var setupHealthAggregator: SetupHealthAggregatorClient {
        get { self[SetupHealthAggregatorClientKey.self] }
        set { self[SetupHealthAggregatorClientKey.self] = newValue }
    }
}
