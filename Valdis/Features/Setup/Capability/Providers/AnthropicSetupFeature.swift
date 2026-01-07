//
//  AnthropicSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2026-01-07.
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct AnthropicSetupFeature {
    private enum CancelID: Hashable {
        case configure
    }

    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String = ProviderDefaults.LLM.Anthropic.baseURL
        var keychainRef: String = ""
        var bearer: String = ""
        var hasStoredSecret: Bool = false
        var isSubmitting: Bool = false
        var contextBudgetTokens: Int = ProviderDefaults.LLM.Anthropic.defaultContextBudgetTokens

        var canSubmit: Bool {
            guard instanceId != nil, providerKind != nil else { return false }
            return isSubmitting == false
        }

        var configBaseURL: String {
            baseURL.nonEmpty ?? ProviderDefaults.LLM.Anthropic.baseURL
        }
    }

    enum Action: Equatable {
        case reset
        case loadInitial(InitialPayload)
        case setBearer(String)
        case updateContextBudget(Int)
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
        var contextBudgetTokens: Int
    }

    enum Response: Equatable {
        case providerReady(InitialPayload)
    }

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.secretsClient) var secretsClient
    @Dependency(\.capabilitySessions) var capabilitySessions
    private let logger = Logger(label: "Setup.AnthropicSetupFeature")

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            return .cancel(id: CancelID.configure)

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL.nonEmpty ?? State().baseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret
            state.contextBudgetTokens = Self.sanitizeContextBudget(payload.contextBudgetTokens)
            return .cancel(id: CancelID.configure)

        case let .setBearer(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.bearer != trimmed || (trimmed.isEmpty && state.hasStoredSecret) {
                state.bearer = trimmed
                state.hasStoredSecret = false
            }
            return .none

        case let .updateContextBudget(raw):
            state.contextBudgetTokens = Self.sanitizeContextBudget(raw)
            return .none

        case .submit:
            guard
                state.canSubmit,
                let instanceId = state.instanceId,
                let providerKind = state.providerKind
            else { return .none }

            state.isSubmitting = true

            let normalizedBaseURL = state.configBaseURL.normalizedURL(defaultScheme: "https")
            let contextBudget = Self.sanitizeContextBudget(state.contextBudgetTokens)

            let secret: String?
            if state.bearer.isEmpty {
                secret = state.hasStoredSecret ? nil : ""
            } else {
                secret = state.bearer
            }

            let storageClient = self.storageClient
            let secretsClient = self.secretsClient
            let capabilitySessions = self.capabilitySessions
            let logger = self.logger

            let configureEffect: Effect<Action> = .run { [
                instanceId,
                providerKind,
                normalizedBaseURL,
                secret,
                storageClient,
                secretsClient,
                capabilitySessions,
                logger
            ] send in
                let currentSnapshot = await storageClient.providerInstances.snapshot(instanceId)
                let shouldUpdateSecret = secret.map { $0.isEmpty == false } ?? false

                let shouldUpdateProvider = currentSnapshot == nil ||
                    currentSnapshot?.baseURL != normalizedBaseURL ||
                    shouldUpdateSecret
                let secretArgument = shouldUpdateSecret ? secret : nil

                if shouldUpdateProvider {
                    logger.info(
                        "anthropic_submit_provider_update",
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
                        "anthropic_submit_provider_skipped",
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
                        "anthropic_submit_selection_update",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    await storageClient.selections.apply(
                        StorageSelectionWrite(
                            capability: .llm,
                            providerKind: providerKind,
                            instanceId: instanceId,
                            resourceID: nil,
                            params: .llm(
                                LLMParams(
                                    contextBudgetTokens: contextBudget,
                                    maxOutputTokens: LLMParams().sanitizedMaxOutputTokens(
                                        contextBudgetTokens: contextBudget,
                                        defaultContextBudgetTokens: contextBudget
                                    )
                                )
                            ),
                            clearParams: false
                        )
                    )
                } else {
                    logger.debug(
                        "anthropic_submit_selection_skipped",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                }

                if shouldOnlyRefreshInventory {
                    logger.debug(
                        "anthropic_submit_refresh_inventory",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    await capabilitySessions.refreshInventory(.llm)
                }

                let snapshot = shouldUpdateProvider
                    ? await storageClient.providerInstances.snapshot(instanceId)
                    : currentSnapshot
                let resolvedBaseURL = snapshot?.baseURL ?? normalizedBaseURL
                let resolvedKeychainRef = snapshot?.keychainRef ?? ""

                let hasSecret: Bool
                if let secretArgument {
                    hasSecret = !secretArgument.isEmpty
                } else {
                    hasSecret = await secretsClient.hasSecret(resolvedKeychainRef)
                }

                await send(
                    .response(
                        .providerReady(
                            .init(
                                instanceId: snapshot?.id ?? instanceId,
                                providerKind: providerKind,
                                baseURL: resolvedBaseURL,
                                keychainRef: resolvedKeychainRef,
                                hasStoredSecret: hasSecret,
                                authKind: .bearer,
                                contextBudgetTokens: contextBudget
                            )
                        )
                    )
                )
            }

            return .concatenate(
                .cancel(id: CancelID.configure),
                configureEffect
            )
            .cancellable(id: CancelID.configure, cancelInFlight: true)

        case let .response(.providerReady(payload)):
            state.isSubmitting = false
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret
            state.bearer = ""
            state.contextBudgetTokens = payload.contextBudgetTokens
            return .none
        }
    }

    private static func sanitizeContextBudget(_ value: Int) -> Int {
        let minTokens = LLMSelectionFeature.State.minContextBudgetTokens
        let maxTokens = LLMSelectionFeature.State.maxContextBudgetTokens
        let step = LLMSelectionFeature.State.contextBudgetStep
        let clamped = max(minTokens, min(value, maxTokens))
        let remainder = clamped % step
        return clamped - remainder
    }
}
