//
//  WorkflowSessionsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct WorkflowSessionsClient: Sendable {
    var resolveLLM: @Sendable (WorkflowLLMSessionRequest) async throws -> WorkflowLLMSession
    var resolveTTS: @Sendable (WorkflowTTSSessionRequest) async throws -> WorkflowTTSSession
    var resolveSTT: @Sendable (WorkflowSTTSessionRequest) async throws -> WorkflowSTTSession
}

struct WorkflowLLMSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
    /// `nil` keeps persisted secrets, an empty string clears the secret, any other value overrides credentials inline.
    var secretOverride: String?
}

struct WorkflowTTSSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct WorkflowSTTSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct WorkflowLLMSession: Sendable {
    var listModels: @Sendable () async throws -> [String]
    var probeConnection: @Sendable () async throws -> Void
}

struct WorkflowTTSSession: Sendable {
    var listVoices: @Sendable () async throws -> [TTSVoice]
}

struct WorkflowSTTSession: Sendable {
    var loadModelSupport: @Sendable () async throws -> STTModelSupport
    var download: @Sendable (_ modelId: String, _ useBackgroundSession: Bool, _ onProgress: @Sendable (Double) -> Void) async throws -> URL
}

extension WorkflowSessionsClient {
    static let unimplemented = Self(
        resolveLLM: { _ in
            XCTFail("WorkflowSessionsClient.resolveLLM is unimplemented")
            return WorkflowLLMSession(
                listModels: { throw WorkflowSessionsUnimplementedError() },
                probeConnection: { throw WorkflowSessionsUnimplementedError() }
            )
        },
        resolveTTS: { _ in
            XCTFail("WorkflowSessionsClient.resolveTTS is unimplemented")
            return WorkflowTTSSession(
                listVoices: { throw WorkflowSessionsUnimplementedError() }
            )
        },
        resolveSTT: { _ in
            XCTFail("WorkflowSessionsClient.resolveSTT is unimplemented")
            return WorkflowSTTSession(
                loadModelSupport: { throw WorkflowSessionsUnimplementedError() },
                download: { _, _, _ in throw WorkflowSessionsUnimplementedError() }
            )
        }
    )
}

private struct WorkflowSessionsUnimplementedError: Error, Sendable {}

private enum WorkflowSessionsClientKey: DependencyKey {
    static let liveValue = WorkflowSessionsClient.unimplemented
}

extension DependencyValues {
    var workflowSessions: WorkflowSessionsClient {
        get { self[WorkflowSessionsClientKey.self] }
        set { self[WorkflowSessionsClientKey.self] = newValue }
    }
}
