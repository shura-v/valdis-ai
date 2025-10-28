//
//  OllamaSetupFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-16.
//

import ComposableArchitecture
import Foundation

@Reducer
struct OllamaSetupFeature {
    private enum CancelID: Hashable {
        case probe
        case configure
    }

    @ObservableState
    struct State: Equatable {
        static let defaultBaseURL = ProviderDefaults.LLM.Ollama.localBaseURL

        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String = Self.defaultBaseURL
        var keychainRef: String = ""
        var bearer: String = ""
        var hasStoredSecret: Bool = false
        var isChecking: Bool = false
        var status: Status = .idle
        var isValid: Bool = false

        var defaultBaseURL: String { Self.defaultBaseURL }

        var canSubmit: Bool {
            guard instanceId != nil, providerKind != nil else { return false }
            return baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false && !isChecking
        }
    }

    enum Status: Equatable {
        case idle
        case success
        case failure(String)
    }

    enum Action: Equatable {
        case reset
        case loadInitial(InitialPayload)
        case setBaseURL(String)
        case useDefaultURL
        case setBearer(String)
        case submit
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String
        var keychainRef: String
        var hasStoredSecret: Bool
        var authKind: AuthKind
    }

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage
    @Dependency(\.workflowSecrets) var workflowSecrets

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            return .merge(
                .cancel(id: CancelID.probe),
                .cancel(id: CancelID.configure)
            )

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL.nonEmpty ?? State.defaultBaseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret

            let cancelEffects: Effect<Action> = .merge(
                .cancel(id: CancelID.configure),
                .cancel(id: CancelID.probe)
            )

            guard
                let instanceId = payload.instanceId,
                let providerKind = payload.providerKind,
                state.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                state.isValid = false
                return cancelEffects
            }

            state.isChecking = true
            state.status = .idle
            state.isValid = false

            let normalizedBaseURL = state.baseURL.normalizedURL()
            let keychainRef = payload.keychainRef
            let authKind = payload.authKind

            let probeEffect: Effect<Action> = .run { [
                instanceId,
                providerKind,
                normalizedBaseURL,
                keychainRef,
                authKind
            ] send in
                await send(.response(.progress(instanceId, .init(isActive: true))))
                do {
                    var descriptor = ProviderDescriptor(
                        id: instanceId,
                        kind: providerKind,
                        baseURL: normalizedBaseURL,
                        keychainRef: keychainRef,
                        connectionType: .http,
                        authKind: authKind
                    )
                    descriptor.credentials = nil

                    let session = try await workflowSessions.resolveLLM(
                        WorkflowLLMSessionRequest(
                            descriptor: descriptor,
                            secretOverride: nil
                        )
                    )
                    try await session.probeConnection()

                    let hasSecret = await workflowSecrets.hasSecret(keychainRef)
                    await send(
                        .response(
                            .providerReady(
                                instanceId,
                                .init(
                                    baseURL: descriptor.baseURL,
                                    keychainRef: keychainRef,
                                    hasStoredSecret: hasSecret
                                )
                            )
                        )
                    )
                    await send(.response(.progress(instanceId, .init(isActive: false))))
                } catch {
                    await send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: error.localizedDescription)
                            )
                        )
                    )
                    await send(.response(.progress(instanceId, .init(isActive: false))))
                }
            }
            .cancellable(id: CancelID.probe, cancelInFlight: true)

            return .merge(cancelEffects, probeEffect)

        case let .setBaseURL(rawValue):
            if state.baseURL != rawValue {
                state.baseURL = rawValue
                state.status = .idle
                state.isValid = false
            }
            return .none

        case .useDefaultURL:
            if state.baseURL != State.defaultBaseURL {
                state.baseURL = State.defaultBaseURL
                state.status = .idle
                state.isValid = false
            }
            return .none

        case let .setBearer(rawValue):
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.bearer != trimmed || (trimmed.isEmpty && state.hasStoredSecret) {
                state.bearer = trimmed
                state.hasStoredSecret = false
                state.status = .idle
                state.isValid = false
            }
            return .none

        case .submit:
            guard
                state.canSubmit,
                let instanceId = state.instanceId,
                let providerKind = state.providerKind
            else { return .none }

            let normalizedBaseURL = state.baseURL.normalizedURL()
            state.baseURL = normalizedBaseURL
            state.isChecking = true
            state.status = .idle
            state.isValid = false

            let secret: String?
            if state.bearer.isEmpty {
                secret = state.hasStoredSecret ? nil : ""
            } else {
                secret = state.bearer
            }

            let keychainRef = state.keychainRef

            let configureEffect: Effect<Action> = .run { [
                instanceId,
                providerKind,
                normalizedBaseURL,
                keychainRef,
                secret
            ] send in
                await send(.response(.progress(instanceId, .init(isActive: true))))
                do {
                    var descriptor = ProviderDescriptor(
                        id: instanceId,
                        kind: providerKind,
                        baseURL: normalizedBaseURL,
                        keychainRef: keychainRef,
                        connectionType: .http,
                        authKind: .bearer
                    )
                    descriptor.credentials = nil

                    let session = try await workflowSessions.resolveLLM(
                        WorkflowLLMSessionRequest(
                            descriptor: descriptor,
                            secretOverride: secret
                        )
                    )
                    try await session.probeConnection()

                    let secretArgument: String?
                    if let secret {
                        secretArgument = secret
                    } else {
                        secretArgument = nil
                    }

                    _ = await workflowStorage.providerInstances.edit(
                        WorkflowProviderInstanceEdit(
                            id: instanceId,
                            baseURL: normalizedBaseURL,
                            storageKind: nil,
                            connectionType: .http,
                            authKind: .bearer,
                            secret: secretArgument,
                            secretSynchronizable: nil
                        )
                    )

                    await workflowStorage.selections.apply(
                        WorkflowSelectionWrite(
                            capability: .llm,
                            providerKind: providerKind,
                            instanceId: instanceId,
                            resourceID: nil,
                            params: .none,
                            clearParams: true
                        )
                    )

                    let snapshot = await workflowStorage.providerInstances.snapshot(instanceId)
                    let resolvedBaseURL = snapshot?.baseURL ?? normalizedBaseURL
                    let resolvedKeychainRef = snapshot?.keychainRef ?? keychainRef

                    let hasSecret: Bool
                    if let secret {
                        hasSecret = !secret.isEmpty
                    } else {
                        hasSecret = await workflowSecrets.hasSecret(resolvedKeychainRef)
                    }

                    await send(
                        .response(
                            .providerReady(
                                instanceId,
                                .init(
                                    baseURL: resolvedBaseURL,
                                    keychainRef: resolvedKeychainRef,
                                    hasStoredSecret: hasSecret
                                )
                            )
                        )
                    )
                    await send(.response(.progress(instanceId, .init(isActive: false))))
                } catch {
                    await send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: error.localizedDescription)
                            )
                        )
                    )
                    await send(.response(.progress(instanceId, .init(isActive: false))))
                }
            }
            .cancellable(id: CancelID.configure, cancelInFlight: true)

            return .merge(
                .cancel(id: CancelID.probe),
                configureEffect
            )

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                state.isChecking = progress.isActive
                if progress.isActive {
                    state.status = .idle
                    state.isValid = false
                } else if case .success = state.status {
                    state.isValid = true
                }
                return .none

            case let .failed(_, error):
                state.isChecking = false
                state.status = .failure(error.message)
                state.isValid = false
                return .none

            case let .providerReady(_, ready):
                state.baseURL = ready.baseURL
                state.keychainRef = ready.keychainRef
                state.hasStoredSecret = ready.hasStoredSecret
                state.bearer = ""
                state.isChecking = false
                state.status = .success
                state.isValid = true
                return .none
            }
        }
    }
}

extension OllamaSetupFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case providerReady(UUID, ProviderReady)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .providerReady(instanceId, _):
                return instanceId
            }
        }
    }

    struct Progress: Equatable {
        var isActive: Bool
    }

    struct Failure: Equatable {
        var message: String
    }

    struct ProviderReady: Equatable {
        var baseURL: String
        var keychainRef: String
        var hasStoredSecret: Bool
    }
}
