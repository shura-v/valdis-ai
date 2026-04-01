//
//  AnthropicSetupFeature.swift
//  Valdis
//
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
        static let defaultBaseURL = ProviderDefaults.LLM.Anthropic.baseURL

        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String = Self.defaultBaseURL
        var keychainRef: String = ""
        var bearer: String = ""
        var hasStoredSecret: Bool = false
        var isSubmitting: Bool = false
        var maxPromptTokens: Int = ProviderDefaults.LLM.Anthropic.maxPromptTokens

        var defaultBaseURL: String { Self.defaultBaseURL }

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
        case setBaseURL(String)
        case useDefaultURL
        case setBearer(String)
        case updateMaxPromptTokens(Int)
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
        var maxPromptTokens: Int
    }

    enum Response: Equatable {
        case providerReady(InitialPayload)
    }

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.secretsClient) var secretsClient
    @Dependency(\.capabilitySessions) var capabilitySessions
    private let logger = Logger(label: "Setup.AnthropicSetupFeature")

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
        case .reset:
            state = State()
            return .cancel(id: CancelID.configure)

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.providerKind = payload.providerKind
            state.baseURL = payload.baseURL.nonEmpty ?? State.defaultBaseURL
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret
            state.maxPromptTokens = Self.sanitizeMaxPromptTokens(payload.maxPromptTokens)
            return .cancel(id: CancelID.configure)

        case let .setBaseURL(raw):
            if state.baseURL != raw {
                state.baseURL = raw
            }
            return .none

        case .useDefaultURL:
            if state.baseURL != State.defaultBaseURL {
                state.baseURL = State.defaultBaseURL
            }
            return .none

        case let .setBearer(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.bearer != trimmed || (trimmed.isEmpty && state.hasStoredSecret) {
                state.bearer = trimmed
                state.hasStoredSecret = false
            }
            return .none

        case let .updateMaxPromptTokens(raw):
            state.maxPromptTokens = Self.sanitizeMaxPromptTokens(raw)
            return .none

        case .submit:
            guard
                state.canSubmit,
                let instanceId = state.instanceId,
                let providerKind = state.providerKind
            else { return .none }

            state.isSubmitting = true

            let normalizedBaseURL = state.configBaseURL.normalizedURL(defaultScheme: "https")
            let promptTokens = Self.sanitizeMaxPromptTokens(state.maxPromptTokens)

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
                                    maxPromptTokens: promptTokens,
                                    maxOutputTokens: LLMParams().sanitizedMaxOutputTokens(
                                        maxCap: ProviderDefaults.LLM.Anthropic.maxOutputTokens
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
                                maxPromptTokens: promptTokens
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
            state.maxPromptTokens = payload.maxPromptTokens
            return .none
            }
        }
    }

    private static func sanitizeMaxPromptTokens(_ value: Int) -> Int {
        let minTokens = LLMSelectionFeature.State.minPromptTokens
        let maxTokens = LLMSelectionFeature.State.maxPromptTokens
        let step = LLMSelectionFeature.State.promptTokensStep
        let clamped = max(minTokens, min(value, maxTokens))
        let remainder = clamped % step
        return clamped - remainder
    }
}
