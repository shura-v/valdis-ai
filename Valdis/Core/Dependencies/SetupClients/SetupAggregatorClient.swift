import Combine
import ComposableArchitecture
import Foundation
import IssueReporting

struct SetupAggregatorClient: Sendable {
    var start: @Sendable () async -> Void
    var stop: @Sendable () async -> Void
    var subscribe: @Sendable () async -> AsyncStream<SetupAggregator.Snapshot>
    var current: @Sendable () async -> SetupAggregator.Snapshot
}

extension SetupAggregatorClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        capabilityStore: StoreOf<CapabilityStore>,
        capabilityEvents: CapabilityEvents,
        installables: StorageInstallablesClient,
        appSettings: AppSettingsDependency
    ) -> Self {
        let languageSource = SetupAggregator.LanguageSource(
            current: {
                await MainActor.run {
                    let store = appSettings()
                    return store.languageCode
                }
            },
            updates: {
                AsyncStream { continuation in
                    let task = Task { @MainActor in
                        let store = appSettings()
                        var previous = store.languageCode
                        for await state in AsyncPublisher(store.publisher) {
                            guard Task.isCancelled == false else { break }
                            let next = state.languageCode
                            if next != previous {
                                previous = next
                                continuation.yield(next)
                            }
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            }
        )
        let serverInferenceSettingsSource = SetupAggregator.ServerInferenceSettingsSource(
            current: {
                await MainActor.run {
                    let store = appSettings()
                    return store.useMacInferenceSettingsForServerBacked
                }
            },
            updates: {
                AsyncStream { continuation in
                    let task = Task { @MainActor in
                        let store = appSettings()
                        var previous = store.useMacInferenceSettingsForServerBacked
                        for await state in AsyncPublisher(store.publisher) {
                            guard Task.isCancelled == false else { break }
                            let next = state.useMacInferenceSettingsForServerBacked
                            if next != previous {
                                previous = next
                                continuation.yield(next)
                            }
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            }
        )
        let aggregator = SetupAggregator(
            capabilitySessions: capabilitySessions,
            capabilityStore: capabilityStore,
            capabilityEvents: capabilityEvents,
            installables: installables,
            languageSource: languageSource,
            serverInferenceSettingsSource: serverInferenceSettingsSource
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
        subscribe: @escaping @Sendable () async -> AsyncStream<SetupAggregator.Snapshot> = {
            AsyncStream { $0.finish() }
        },
        current: @escaping @Sendable () async -> SetupAggregator.Snapshot = {
            SetupAggregator.Snapshot(channels: [:])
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
            reportIssue("SetupAggregatorClient.start is unimplemented")
        },
        stop: {
            reportIssue("SetupAggregatorClient.stop is unimplemented")
        },
        subscribe: {
            reportIssue("SetupAggregatorClient.subscribe is unimplemented")
            return AsyncStream { $0.finish() }
        },
        current: {
            reportIssue("SetupAggregatorClient.current is unimplemented")
            return SetupAggregator.Snapshot(channels: [:])
        }
    )
}

private enum SetupAggregatorClientKey: DependencyKey {
    static let liveValue = SetupAggregatorClient.unimplemented
    static let testValue = SetupAggregatorClient.unimplemented
    static let previewValue = SetupAggregatorClient.unimplemented
}

extension DependencyValues {
    var setupAggregator: SetupAggregatorClient {
        get { self[SetupAggregatorClientKey.self] }
        set { self[SetupAggregatorClientKey.self] = newValue }
    }
}
