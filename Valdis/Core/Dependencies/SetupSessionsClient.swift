import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct SetupSessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var runListModels: @Sendable (_ provider: ProviderSnapshot, _ forceRefresh: Bool) async throws -> [String]
    var runProbeLLM: @Sendable (_ provider: ProviderSnapshot) async throws -> Void
    var runListVoices: @Sendable (_ provider: ProviderSnapshot, _ forceRefresh: Bool) async throws -> [TTSVoice]
    var runProbeTTS: @Sendable (_ provider: ProviderSnapshot) async throws -> Void
    var runLoadModelSupport: @Sendable (_ provider: ProviderSnapshot) async throws -> STTModelSupport
    var runDownloadModel:
        @Sendable (
            _ provider: ProviderSnapshot,
            _ modelID: String,
            _ useBackgroundSession: Bool,
            _ onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL
    var runProbeSTT: @Sendable (_ provider: ProviderSnapshot) async throws -> Void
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
            runListModels: { provider, forceRefresh in
                try await implementation.listModels(provider: provider, forceRefresh: forceRefresh)
            },
            runProbeLLM: { provider in
                _ = try await implementation.listModels(provider: provider, forceRefresh: true)
            },
            runListVoices: { provider, forceRefresh in
                try await implementation.listVoices(provider: provider, forceRefresh: forceRefresh)
            },
            runProbeTTS: { provider in
                _ = try await implementation.listVoices(provider: provider, forceRefresh: true)
            },
            runLoadModelSupport: { provider in
                try await implementation.loadModelSupport(provider: provider)
            },
            runDownloadModel: { provider, modelID, useBackgroundSession, onProgress in
                try await implementation.downloadModel(
                    provider: provider,
                    modelID: modelID,
                    useBackgroundSession: useBackgroundSession,
                    onProgress: onProgress
                )
            },
            runProbeSTT: { provider in
                _ = try await implementation.loadModelSupport(provider: provider)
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
        runListModels: { provider, _ in
            XCTFail("SetupSessionsClient.runListModels(provider: \(provider.id)) is unimplemented")
            return []
        },
        runProbeLLM: { provider in
            XCTFail("SetupSessionsClient.runProbeLLM(provider: \(provider.id)) is unimplemented")
        },
        runListVoices: { provider, _ in
            XCTFail("SetupSessionsClient.runListVoices(provider: \(provider.id)) is unimplemented")
            return []
        },
        runProbeTTS: { provider in
            XCTFail("SetupSessionsClient.runProbeTTS(provider: \(provider.id)) is unimplemented")
        },
        runLoadModelSupport: { provider in
            XCTFail("SetupSessionsClient.runLoadModelSupport(provider: \(provider.id)) is unimplemented")
            return .empty
        },
        runDownloadModel: { provider, modelID, _, _ in
            XCTFail("SetupSessionsClient.runDownloadModel(provider: \(provider.id), modelID: \(modelID)) is unimplemented")
            return URL(fileURLWithPath: "/dev/null")
        },
        runProbeSTT: { provider in
            XCTFail("SetupSessionsClient.runProbeSTT(provider: \(provider.id)) is unimplemented")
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
    case capabilityMismatch(expected: Capability, actual: Capability)
    case providerMismatch(expected: UUID, actual: UUID?)
    case sessionUnavailable(Capability)

    var errorDescription: String? {
        switch self {
        case let .capabilityMismatch(expected, actual):
            return "Capability mismatch. Expected \(expected.rawValue), got \(actual.rawValue)."
        case let .providerMismatch(expected, actual):
            let actualDescription = actual.map { "\($0)" } ?? "none"
            return "Provider mismatch. Expected \(expected), active \(actualDescription)."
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
