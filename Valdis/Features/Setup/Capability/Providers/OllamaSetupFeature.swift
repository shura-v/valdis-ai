//
//  OllamaSetupFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-16.
//

import ComposableArchitecture
import Foundation
import Logging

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

        var defaultBaseURL: String { Self.defaultBaseURL }

        var canSubmit: Bool {
            guard instanceId != nil, providerKind != nil else { return false }
            return baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false && !isChecking
        }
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

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.secretsClient) var secretsClient
    @Dependency(\.capabilitySessions) var capabilitySessions
    private let logger = Logger(label: "Setup.OllamaSetupFeature")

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
                payload.instanceId != nil,
                let providerKind = payload.providerKind,
                state.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                return cancelEffects
            }

            state.providerKind = providerKind

            return cancelEffects

        case let .setBaseURL(rawValue):
            if state.baseURL != rawValue {
                state.baseURL = rawValue
            }
            return .none

        case .useDefaultURL:
            if state.baseURL != State.defaultBaseURL {
                state.baseURL = State.defaultBaseURL
            }
            return .none

        case let .setBearer(rawValue):
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.bearer != trimmed || (trimmed.isEmpty && state.hasStoredSecret) {
                state.bearer = trimmed
                state.hasStoredSecret = false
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

            let secret: String?
            if state.bearer.isEmpty {
                secret = state.hasStoredSecret ? nil : ""
            } else {
                secret = state.bearer
            }

            let keychainRef = state.keychainRef

            let storageClient = self.storageClient
            let secretsClient = self.secretsClient
            let capabilitySessions = self.capabilitySessions
            let logger = self.logger

            let configureEffect: Effect<Action> = .run { [
                instanceId,
                providerKind,
                normalizedBaseURL,
                keychainRef,
                secret,
                storageClient,
                secretsClient,
                capabilitySessions,
                logger
            ] send in
                do {
                    let currentSnapshot = await storageClient.providerInstances.snapshot(instanceId)
                    let shouldUpdateSecret = secret.map { $0.isEmpty == false } ?? false
                    let shouldUpdateProvider = currentSnapshot == nil ||
                        currentSnapshot?.baseURL != normalizedBaseURL ||
                        shouldUpdateSecret
                    let secretArgument = shouldUpdateSecret ? secret : nil

                    if shouldUpdateProvider {
                        logger.info(
                            "ollama_submit_provider_update",
                            metadata: [
                                "instanceId": .string(instanceId.uuidString),
                                "baseURL": .string(normalizedBaseURL)
                            ]
                        )
                        _ = await storageClient.providerInstances.edit(
                            StorageProviderInstanceEdit(
                                id: instanceId,
                                baseURL: normalizedBaseURL,
                                authKind: .bearer,
                                secret: secretArgument,
                                secretSynchronizable: nil
                            )
                        )
                    } else {
                        logger.debug(
                            "ollama_submit_provider_skipped",
                            metadata: ["instanceId": .string(instanceId.uuidString)]
                        )
                    }

                    let selectionSnapshot = await storageClient.selections.snapshot(.llm)
                    let selectionNeedsUpdate: Bool
                    if let selectionSnapshot {
                        selectionNeedsUpdate = selectionSnapshot.instanceId != instanceId || shouldUpdateProvider
                    } else {
                        selectionNeedsUpdate = true
                    }
                    let shouldOnlyRefreshInventory = !shouldUpdateProvider && !selectionNeedsUpdate

                    if selectionNeedsUpdate {
                        logger.info(
                            "ollama_submit_selection_update",
                            metadata: ["instanceId": .string(instanceId.uuidString)]
                        )
                        await storageClient.selections.apply(
                            StorageSelectionWrite(
                                capability: .llm,
                                providerKind: providerKind,
                                instanceId: instanceId,
                                resourceID: nil,
                                params: .llm(nil),
                                clearParams: false
                            )
                        )
                    } else {
                        logger.debug(
                            "ollama_submit_selection_skipped",
                            metadata: ["instanceId": .string(instanceId.uuidString)]
                        )
                    }

                    if shouldOnlyRefreshInventory {
                        logger.debug(
                            "ollama_submit_refresh_inventory",
                            metadata: ["instanceId": .string(instanceId.uuidString)]
                        )
                        await capabilitySessions.refreshInventory(.llm)
                    }

                    let snapshot = shouldUpdateProvider
                        ? await storageClient.providerInstances.snapshot(instanceId)
                        : currentSnapshot
                    let resolvedBaseURL = snapshot?.baseURL ?? normalizedBaseURL
                    let resolvedKeychainRef = snapshot?.keychainRef ?? keychainRef

                    let hasSecret: Bool
                    if let secretArgument {
                        hasSecret = !secretArgument.isEmpty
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

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                state.isChecking = progress.isActive
                return .none

            case .failed:
                state.isChecking = false
                return .none

            case let .providerReady(_, ready):
                state.baseURL = ready.baseURL
                state.keychainRef = ready.keychainRef
                state.hasStoredSecret = ready.hasStoredSecret
                state.bearer = ""
                state.isChecking = false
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
