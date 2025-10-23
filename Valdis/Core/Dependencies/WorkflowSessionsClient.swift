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
    var download: @Sendable (_ modelId: String, _ useBackgroundSession: Bool, _ onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

extension WorkflowSessionsClient {
    static func live(sessionFactory: SessionFactory) -> Self {
        let resolver = WorkflowSessionResolver(sessionFactory: sessionFactory)
        return Self(
            resolveLLM: { request in
                try await resolver.resolveLLM(request)
            },
            resolveTTS: { request in
                try await resolver.resolveTTS(request)
            },
            resolveSTT: { request in
                try await resolver.resolveSTT(request)
            }
        )
    }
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

private actor WorkflowSessionResolver {
    private let sessionFactory: SessionFactory

    init(sessionFactory: SessionFactory) {
        self.sessionFactory = sessionFactory
    }

    func resolveLLM(_ request: WorkflowLLMSessionRequest) async throws -> WorkflowLLMSession {
        let session = try await resolveLLMSession(
            descriptor: request.descriptor,
            secretOverride: request.secretOverride
        )

        return WorkflowLLMSession(
            listModels: {
                try await session.listModels()
            },
            probeConnection: {
                try await session.probeConnection()
            }
        )
    }

    func resolveTTS(_ request: WorkflowTTSSessionRequest) async throws -> WorkflowTTSSession {
        guard let session = await sessionFactory.get(
            TTSProvider.self,
            descriptor: request.descriptor
        ) else {
            throw SessionFactoryError.providerUnavailable("Unable to resolve TTS provider")
        }

        return WorkflowTTSSession(
            listVoices: {
                try await session.listVoices()
            }
        )
    }

    func resolveSTT(_ request: WorkflowSTTSessionRequest) async throws -> WorkflowSTTSession {
        guard let session = await sessionFactory.get(
            STTProvider.self,
            descriptor: request.descriptor
        ) else {
            throw SessionFactoryError.providerUnavailable("Unable to resolve STT provider")
        }

        return WorkflowSTTSession(
            loadModelSupport: {
                await session.loadModelSupport()
            },
            download: { modelId, useBackgroundSession, onProgress in
                try await session.download(
                    variant: modelId,
                    useBackgroundSession: useBackgroundSession,
                    onProgress: { fraction in
                        onProgress(fraction)
                    }
                )
            }
        )
    }

    private func resolveLLMSession(
        descriptor: ProviderDescriptor,
        secretOverride: String?
    ) async throws -> ProviderSession<any LLMProvider> {
        if let override = secretOverride {
            if override.isEmpty {
                return try await resolveLLMSessionWithoutCredentials(descriptor: descriptor)
            }

            var overrideDescriptor = descriptor
            overrideDescriptor.keychainRef = ""
            overrideDescriptor.credentials = override
            overrideDescriptor.authKind = .bearer

            guard let session = await sessionFactory.get(
                LLMProvider.self,
                descriptor: overrideDescriptor
            ) else {
                throw SessionFactoryError.providerUnavailable(
                    "Unable to resolve provider with inline credentials"
                )
            }
            return session
        }

        if descriptor.keychainRef.isEmpty == false {
            var keychainDescriptor = descriptor
            keychainDescriptor.credentials = nil

            guard let session = await sessionFactory.get(
                LLMProvider.self,
                descriptor: keychainDescriptor
            ) else {
                throw SessionFactoryError.providerUnavailable(
                    "Unable to resolve provider for keychain reference \(descriptor.keychainRef)"
                )
            }
            return session
        }

        return try await resolveLLMSessionWithoutCredentials(descriptor: descriptor)
    }

    private func resolveLLMSessionWithoutCredentials(
        descriptor: ProviderDescriptor
    ) async throws -> ProviderSession<any LLMProvider> {
        var fallbackDescriptor = descriptor
        fallbackDescriptor.keychainRef = ""
        fallbackDescriptor.credentials = descriptor.credentials ?? ""
        if fallbackDescriptor.credentials?.isEmpty == false {
            fallbackDescriptor.authKind = .bearer
        }

        guard let session = await sessionFactory.get(
            LLMProvider.self,
            descriptor: fallbackDescriptor
        ) else {
            throw SessionFactoryError.providerUnavailable(
                "Unable to resolve provider without credentials"
            )
        }
        return session
    }
}

private enum WorkflowSessionsClientKey: DependencyKey {
    static let liveValue = WorkflowSessionsClient.unimplemented
}

extension DependencyValues {
    var workflowSessions: WorkflowSessionsClient {
        get { self[WorkflowSessionsClientKey.self] }
        set { self[WorkflowSessionsClientKey.self] = newValue }
    }
}
