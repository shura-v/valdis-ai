//
//  OllamaSetupFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-16.
//

import ComposableArchitecture
import Foundation

struct OllamaSetupFeature: Reducer {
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

    @Dependency(\.workflowRuntime) var workflowRuntime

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
                let events = await workflowRuntime.run(.llm(.probeProvider(probeIntent)))
                for await event in events {
                    await send(.runtimeEvent(event))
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
                let events = await workflowRuntime.run(.llm(.configureProvider(intent)))
                for await event in events {
                    await send(.runtimeEvent(event))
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

