import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct SetupSessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var runListModels: @Sendable (_ forceRefresh: Bool) async throws -> [CapabilityInventoryItem]
    var runProbeLLM: @Sendable () async throws -> Void
    var runListVoices: @Sendable (_ forceRefresh: Bool) async throws -> [CapabilityInventoryItem]
    var runProbeTTS: @Sendable () async throws -> Void
    var runLoadModelSupport: @Sendable () async throws -> STTModelSupport
    var runDownloadModel:
        @Sendable (
            _ modelID: String,
            _ useBackgroundSession: Bool,
            _ onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL
    var runProbeSTT: @Sendable () async throws -> Void
    var addBeforeDisconnectHook:
        @Sendable (
            _ capability: Capability,
            _ action: @Sendable @escaping () async -> Void
        ) async -> DisconnectHookToken?
    var removeBeforeDisconnectHook: @Sendable (_ token: DisconnectHookToken) async -> Void
}

extension SetupSessionsClient {
    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
    }
}

// MARK: - Live implementation

extension SetupSessionsClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        sessionPolicy: SessionPolicy,
        appleVoices: AppleTTSVoicesClient? = nil,
        logger: Logger = Logger(label: "SetupSessionsClient")
    ) -> Self {
        let implementation = SetupSessionsClientImplementation(
            capabilitySessions: capabilitySessions,
            sessionPolicy: sessionPolicy,
            appleVoices: appleVoices,
            logger: logger
        )

        return Self(
            current: { capability in
                await capabilitySessions.current(capability)
            },
            observeStream: { capability, replay in
                capabilitySessions.observe(capability, replayCurrent: replay)
            },
            runListModels: { forceRefresh in
                try await implementation.listModels(forceRefresh: forceRefresh)
            },
            runProbeLLM: {
                _ = try await implementation.listModels(forceRefresh: true)
            },
            runListVoices: { forceRefresh in
                try await implementation.listVoices(forceRefresh: forceRefresh)
            },
            runProbeTTS: {
                _ = try await implementation.listVoices(forceRefresh: true)
            },
            runLoadModelSupport: {
                try await implementation.loadModelSupport()
            },
            runDownloadModel: { modelID, useBackgroundSession, onProgress in
                try await implementation.downloadModel(
                    modelID: modelID,
                    useBackgroundSession: useBackgroundSession,
                    onProgress: onProgress
                )
            },
            runProbeSTT: {
                _ = try await implementation.loadModelSupport()
            },
            addBeforeDisconnectHook: { capability, action in
                await capabilitySessions.addBeforeDisconnectHook(capability, action)
            },
            removeBeforeDisconnectHook: { token in
                await capabilitySessions.removeBeforeDisconnectHook(token)
            }
        )
    }
}

// MARK: - Unimplemented

extension SetupSessionsClient {
    static let unimplemented = Self(
        current: { capability in
            XCTFail("SetupSessionsClient.current(\(capability)) is unimplemented")
            return nil
        },
        observeStream: { capability, _ in
            XCTFail("SetupSessionsClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in continuation.finish() }
        },
        runListModels: { _ in
            XCTFail("SetupSessionsClient.runListModels is unimplemented")
            return []
        },
        runProbeLLM: {
            XCTFail("SetupSessionsClient.runProbeLLM is unimplemented")
        },
        runListVoices: { _ in
            XCTFail("SetupSessionsClient.runListVoices is unimplemented")
            return []
        },
        runProbeTTS: {
            XCTFail("SetupSessionsClient.runProbeTTS is unimplemented")
        },
        runLoadModelSupport: {
            XCTFail("SetupSessionsClient.runLoadModelSupport is unimplemented")
            return .empty
        },
        runDownloadModel: { modelID, _, _ in
            XCTFail("SetupSessionsClient.runDownloadModel(modelID: \(modelID)) is unimplemented")
            return URL(fileURLWithPath: "/dev/null")
        },
        runProbeSTT: {
            XCTFail("SetupSessionsClient.runProbeSTT is unimplemented")
        },
        addBeforeDisconnectHook: { capability, _ in
            XCTFail("SetupSessionsClient.addBeforeDisconnectHook(\(capability)) is unimplemented")
            return nil
        },
        removeBeforeDisconnectHook: { _ in
            XCTFail("SetupSessionsClient.removeBeforeDisconnectHook is unimplemented")
        }
    )
}

// MARK: - Dependency wiring

private enum SetupSessionsClientKey: DependencyKey {
    static let liveValue: SetupSessionsClient = .unimplemented
    static let testValue: SetupSessionsClient = .unimplemented
    static let previewValue: SetupSessionsClient = .unimplemented
}

extension DependencyValues {
    var setupSessions: SetupSessionsClient {
        get { self[SetupSessionsClientKey.self] }
        set { self[SetupSessionsClientKey.self] = newValue }
    }
}

// MARK: - Errors

enum SetupSessionsError: Error, LocalizedError, Equatable, Sendable {
    case sessionUnavailable(Capability)

    var errorDescription: String? {
        switch self {
        case let .sessionUnavailable(capability):
            return "Session for capability \(capability.rawValue) is not connected."
        }
    }
}

// MARK: - Implementation container

struct SetupSessionsClientImplementation {
    let capabilitySessions: CapabilitySessionsClient
    let sessionPolicy: SessionPolicy
    let appleVoices: AppleTTSVoicesClient?
    let logger: Logger
}
