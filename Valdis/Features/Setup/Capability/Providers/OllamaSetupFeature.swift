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
        case sessionObservation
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
        var sessionPhase: SessionPhase = .idle
        var sessionFailureMessage: String?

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
        case sessionStateChanged(SessionState?)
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

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.secretsClient) var secretsClient

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            return .merge(
                .cancel(id: CancelID.probe),
                .cancel(id: CancelID.configure),
                .cancel(id: CancelID.sessionObservation)
            )

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL.nonEmpty ?? State.defaultBaseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret
            state.status = .idle
            state.isValid = false
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil

            let cancelEffects: Effect<Action> = .merge(
                .cancel(id: CancelID.configure),
                .cancel(id: CancelID.probe),
                .cancel(id: CancelID.sessionObservation)
            )

            guard
                let instanceId = payload.instanceId,
                let providerKind = payload.providerKind,
                state.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                state.isValid = false
                return cancelEffects
            }

            state.status = .idle
            state.providerKind = providerKind

            let setupSessions = self.setupSessions

            let observation = Effect<Action>.run { [instanceId] send in
                if let current = await setupSessions.current(.llm) {
                    if current.provider?.id == instanceId {
                        await send(.sessionStateChanged(current))
                    } else {
                        await send(.sessionStateChanged(nil))
                    }
                } else {
                    await send(.sessionStateChanged(nil))
                }

                let stream = setupSessions.observe(.llm)
                for await sessionState in stream {
                    if sessionState.provider?.id == instanceId {
                        await send(.sessionStateChanged(sessionState))
                    } else if sessionState.provider == nil {
                        await send(.sessionStateChanged(nil))
                    } else {
                        await send(.sessionStateChanged(nil))
                    }
                }
            }
            .cancellable(id: CancelID.sessionObservation, cancelInFlight: true)

            return .merge(cancelEffects, observation)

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

            let storageClient = self.storageClient
            let secretsClient = self.secretsClient

            let configureEffect: Effect<Action> = .run { [
                instanceId,
                providerKind,
                normalizedBaseURL,
                keychainRef,
                secret,
                storageClient,
                secretsClient
            ] send in
                do {
                    let secretArgument: String?
                    if let secret {
                        secretArgument = secret
                    } else {
                        secretArgument = nil
                    }

                    _ = await storageClient.providerInstances.edit(
                        StorageProviderInstanceEdit(
                            id: instanceId,
                            baseURL: normalizedBaseURL,
                            authKind: .bearer,
                            secret: secretArgument,
                            secretSynchronizable: nil
                        )
                    )

                    await storageClient.selections.apply(
                        StorageSelectionWrite(
                            capability: .llm,
                            providerKind: providerKind,
                            instanceId: instanceId,
                            resourceID: nil,
                            params: .none,
                            clearParams: true
                        )
                    )

                    let snapshot = await storageClient.providerInstances.snapshot(instanceId)
                    let resolvedBaseURL = snapshot?.baseURL ?? normalizedBaseURL
                    let resolvedKeychainRef = snapshot?.keychainRef ?? keychainRef

                    let hasSecret: Bool
                    if let secret {
                        hasSecret = !secret.isEmpty
                    } else {
                        hasSecret = await secretsClient.hasSecret(resolvedKeychainRef)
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
                } catch is CancellationError {
                    // Ignore cancellation
                } catch {
                    await send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: error.localizedDescription)
                            )
                        )
                    )
                }
            }
            .cancellable(id: CancelID.configure, cancelInFlight: true)

            return .merge(
                .cancel(id: CancelID.probe),
                configureEffect
            )

        case let .sessionStateChanged(sessionState):
            guard let instanceId = state.instanceId else { return .none }

            guard let sessionState = sessionState else {
                state.sessionPhase = .idle
                state.sessionFailureMessage = nil
                state.isChecking = false
                state.status = .idle
                state.isValid = false
                return .none
            }

            guard sessionState.provider?.id == instanceId else {
                return .none
            }

            state.sessionPhase = sessionState.phase
            state.sessionFailureMessage = sessionState.failure?.message

            switch sessionState.phase {
            case .connecting, .disconnecting:
                state.isChecking = true
                if case .failure = state.status {
                    // keep failure until resolved
                } else {
                    state.status = .idle
                }
            case .connected:
                state.isChecking = false
                state.status = .success
                state.isValid = true
            case .failed:
                state.isChecking = false
                let message = sessionState.failure?.message ?? "Connection failed"
                state.status = .failure(message)
                state.isValid = false
            case .idle, .noop:
                state.isChecking = false
                if case .success = state.status {
                    state.isValid = true
                } else if case .failure = state.status {
                    // keep failure message
                } else {
                    state.status = .idle
                }
            }
            return .none

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                let sessionActive = state.sessionPhase == .connecting || state.sessionPhase == .disconnecting
                state.isChecking = progress.isActive || sessionActive
                if progress.isActive {
                    state.status = .idle
                    state.isValid = false
                } else if case .success = state.status {
                    state.isValid = true
                }
                return .none

            case let .failed(_, error):
                state.status = .failure(error.message)
                state.sessionFailureMessage = error.message
                state.sessionPhase = .failed
                state.isChecking = state.sessionPhase == .connecting || state.sessionPhase == .disconnecting
                state.isValid = false
                return .none

            case let .providerReady(_, ready):
                state.baseURL = ready.baseURL
                state.keychainRef = ready.keychainRef
                state.hasStoredSecret = ready.hasStoredSecret
                state.bearer = ""
                if state.sessionPhase == .connected {
                    state.status = .success
                    state.isValid = true
                    state.isChecking = false
                }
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
