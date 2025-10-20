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
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String
        var keychainRef: String
        var hasStoredSecret: Bool
    }

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage
    @Dependency(\.workflowSecrets) var workflowSecrets

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            return .none

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL.nonEmpty ?? State.defaultBaseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret

            guard
                let instanceId = payload.instanceId,
                let providerKind = payload.providerKind,
                state.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                state.isValid = false
                return .none
            }

            state.isChecking = true
            state.status = .idle
            state.isValid = false

            let probeIntent = LLMProbeProviderIntent(
                instanceId: instanceId,
                providerKind: providerKind,
                baseURL: state.baseURL,
                keychainRef: payload.keychainRef
            )

            return .run { send in
                await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: true)))
                do {
                    var descriptor = ProviderDescriptor(
                        kind: providerKind,
                        baseURL: state.baseURL.normalizedURL(),
                        keychainRef: payload.keychainRef
                    )
                    descriptor.credentials = nil

                    let session = try await workflowSessions.resolveLLM(
                        WorkflowLLMSessionRequest(
                            descriptor: descriptor,
                            secretOverride: nil
                        )
                    )
                    try await session.probeConnection()

                    let hasSecret = await workflowSecrets.hasSecret(payload.keychainRef)
                    await send(
                        .runtimeEvent(
                            .llmProviderReady(
                                instanceId: instanceId,
                                baseURL: descriptor.baseURL,
                                keychainRef: payload.keychainRef,
                                hasStoredSecret: hasSecret
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: false)))
                } catch {
                    await send(
                        .runtimeEvent(
                            .error(
                                instanceId: instanceId,
                                message: error.localizedDescription
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: false)))
                }
            }
            .cancellable(id: CancelID.probe, cancelInFlight: true)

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

            let intent = LLMConfigureProviderIntent(
                instanceId: instanceId,
                providerKind: providerKind,
                baseURL: normalizedBaseURL,
                keychainRef: state.keychainRef,
                secret: secret
            )

            let configureEffect: Effect<Action> = .run { send in
                await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: true)))
                do {
                    var descriptor = ProviderDescriptor(
                        kind: providerKind,
                        baseURL: normalizedBaseURL,
                        keychainRef: state.keychainRef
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
                    let resolvedKeychainRef = snapshot?.keychainRef ?? state.keychainRef

                    let hasSecret: Bool
                    if let secret {
                        hasSecret = !secret.isEmpty
                    } else {
                        hasSecret = await workflowSecrets.hasSecret(resolvedKeychainRef)
                    }

                    await send(
                        .runtimeEvent(
                            .llmProviderReady(
                                instanceId: instanceId,
                                baseURL: resolvedBaseURL,
                                keychainRef: resolvedKeychainRef,
                                hasStoredSecret: hasSecret
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: false)))
                } catch {
                    await send(
                        .runtimeEvent(
                            .error(
                                instanceId: instanceId,
                                message: error.localizedDescription
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: false)))
                }
            }
            .cancellable(id: CancelID.configure, cancelInFlight: true)

            return .merge(
                .cancel(id: CancelID.probe),
                configureEffect
            )

        case let .runtimeEvent(event):
            switch event {
            case let .progress(instanceId, isActive):
                guard instanceId == state.instanceId else { return .none }
                state.isChecking = isActive
                if isActive {
                    state.status = .idle
                    state.isValid = false
                } else if case .success = state.status {
                    state.isValid = true
                }
                return .none

            case let .error(instanceId, message):
                guard instanceId == state.instanceId else { return .none }
                state.isChecking = false
                state.status = .failure(message)
                state.isValid = false
                return .none

            case let .llmProviderReady(instanceId, baseURL, keychainRef, hasStoredSecret):
                guard instanceId == state.instanceId else { return .none }
                state.baseURL = baseURL
                state.keychainRef = keychainRef
                state.hasStoredSecret = hasStoredSecret
                state.bearer = ""
                state.isChecking = false
                state.status = .success
                state.isValid = true
                return .none

            default:
                return .none
            }
        }
    }
}

