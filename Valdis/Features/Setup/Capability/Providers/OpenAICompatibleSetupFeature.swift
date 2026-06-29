//
//  OpenAICompatibleSetupFeature.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct OpenAICompatibleSetupFeature {
    private enum CancelID: Hashable {
        case configure
    }

    @ObservableState
    struct State: Equatable {
        static let defaultReferer = AppEnvironment.shared.siteURL

        var instanceId: UUID?
        var providerKind: ProviderKind?
        var baseURL: String = ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL
        var keychainRef: String = ""
        var bearer: String = ""
        var hasStoredSecret: Bool = false
        var isSubmitting: Bool = false
        var openAICompatibleKind: String = "openai"
        var maxPromptTokens: Int = ProviderDefaults.LLM.OpenAICompatible.maxPromptTokens

        var canSubmit: Bool {
            guard instanceId != nil, providerKind != nil else { return false }
            return isSubmitting == false
        }

        var referer: String { Self.defaultReferer.absoluteString }

        var configBaseURL: String {
            ProviderDefaults.LLM.OpenAICompatible.baseURL(for: openAICompatibleKind)
        }

        var usesEditableBaseURL: Bool {
            ProviderDefaults.LLM.OpenAICompatible.isLocalKind(openAICompatibleKind)
        }

        var usesOptionalBearer: Bool {
            ProviderDefaults.LLM.OpenAICompatible.isLocalKind(openAICompatibleKind)
        }

        var defaultBaseURL: String { configBaseURL }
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
        var openAICompatibleKind: String
        var maxPromptTokens: Int
    }

    enum Response: Equatable {
        case providerReady(InitialPayload)
    }

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.secretsClient) var secretsClient
    @Dependency(\.capabilitySessions) var capabilitySessions
    private let logger = Logger(label: "Setup.OpenAICompatibleSetupFeature")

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
            let kind = payload.openAICompatibleKind.nonEmpty ?? "openai"
            state.openAICompatibleKind = kind
            if kind == "lmstudio" {
                state.baseURL = Self.normalizeLMStudioBaseURL(
                    payload.baseURL.nonEmpty ?? state.configBaseURL
                )
            } else if kind == "openai-compatible" {
                state.baseURL = (payload.baseURL.nonEmpty ?? state.configBaseURL)
                    .normalizedURL(defaultScheme: "https")
            } else {
                state.baseURL = payload.baseURL.nonEmpty ?? state.configBaseURL
            }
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
            if state.baseURL != state.defaultBaseURL {
                state.baseURL = state.defaultBaseURL
            }
            return .none

        case let .setBearer(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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

            state.isSubmitting = true

            let kind = state.openAICompatibleKind.nonEmpty ?? "openai"
            let usesOptionalBearer = state.usesOptionalBearer
            let resolvedAuthKind: AuthKind
            if usesOptionalBearer, state.bearer.isEmpty, state.hasStoredSecret == false {
                resolvedAuthKind = .none
            } else {
                resolvedAuthKind = .bearer
            }
            let normalizedBaseURL: String
            if kind == "lmstudio" {
                normalizedBaseURL = Self.normalizeLMStudioBaseURL(state.baseURL)
            } else if kind == "openai-compatible" {
                normalizedBaseURL = (state.baseURL.nonEmpty ?? state.configBaseURL)
                    .normalizedURL(defaultScheme: "https")
            } else {
                normalizedBaseURL = state.configBaseURL.normalizedURL(defaultScheme: "https")
            }
            state.baseURL = normalizedBaseURL
            let promptTokens = Self.sanitizeMaxPromptTokens(state.maxPromptTokens)
            let hasStoredSecret = state.hasStoredSecret

            let secret: String?
            if usesOptionalBearer, resolvedAuthKind == .none {
                secret = ""
            } else if state.bearer.isEmpty {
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
                kind,
                resolvedAuthKind,
                usesOptionalBearer,
                hasStoredSecret,
                secret,
                storageClient,
                secretsClient,
                capabilitySessions,
                logger
            ] send in
                let currentSnapshot = await storageClient.providerInstances.snapshot(instanceId)
                let shouldUpdateSecret = secret.map { $0.isEmpty == false } ?? false
                let shouldClearSecret = usesOptionalBearer &&
                    resolvedAuthKind == .none &&
                    (hasStoredSecret || (currentSnapshot?.keychainRef.isEmpty == false))
                var params = currentSnapshot?.params ?? ProviderInstanceParams()
                params.openAICompatibleKind = kind

                let shouldUpdateProvider = currentSnapshot == nil ||
                    currentSnapshot?.baseURL != normalizedBaseURL ||
                    currentSnapshot?.authKind != resolvedAuthKind ||
                    shouldClearSecret ||
                    shouldUpdateSecret ||
                    currentSnapshot?.params != params
                let secretArgument: String?
                if shouldClearSecret {
                    secretArgument = ""
                } else if shouldUpdateSecret {
                    secretArgument = secret
                } else {
                    secretArgument = nil
                }

                if shouldUpdateProvider {
                    logger.info(
                        "openai_compatible_submit_provider_update",
                        metadata: [
                            "instanceId": .string(instanceId.uuidString),
                            "baseURL": .string(normalizedBaseURL)
                        ]
                    )
                    _ = await storageClient.providerInstances.edit(
                        StorageProviderInstanceEdit(
                            id: instanceId,
                            baseURL: normalizedBaseURL,
                            authKind: resolvedAuthKind,
                            secret: secretArgument,
                            secretSynchronizable: nil,
                            params: params
                        )
                    )
                } else {
                    logger.debug(
                        "openai_compatible_submit_provider_skipped",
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
                        "openai_compatible_submit_selection_update",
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
                                        maxCap: ProviderDefaults.LLM.OpenAICompatible.maxOutputTokens
                                    )
                                )
                            ),
                            clearParams: false
                        )
                    )
                } else {
                    logger.debug(
                        "openai_compatible_submit_selection_skipped",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                }

                if shouldOnlyRefreshInventory {
                    logger.debug(
                        "openai_compatible_submit_refresh_inventory",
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
                } else if resolvedAuthKind == .none {
                    hasSecret = false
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
                                authKind: resolvedAuthKind,
                                openAICompatibleKind: params.openAICompatibleKind ?? "openai",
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
            state.openAICompatibleKind = payload.openAICompatibleKind
            state.bearer = ""
            state.maxPromptTokens = payload.maxPromptTokens
            return .none

        case let .updateMaxPromptTokens(raw):
            state.maxPromptTokens = Self.sanitizeMaxPromptTokens(raw)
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

    private static func normalizeLMStudioBaseURL(_ raw: String) -> String {
        let fallback = ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL
            .normalizedURL(defaultScheme: "http")
        let normalized = (raw.nonEmpty ?? fallback)
            .normalizedURL(defaultScheme: "http")
        guard
            var components = URLComponents(string: normalized),
            components.host?.isEmpty == false
        else {
            return fallback
        }
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") && path.isEmpty == false {
            path.removeLast()
        }
        if path.hasSuffix("/v1") {
            path.removeLast(3)
            components.percentEncodedPath = path
        } else {
            components.percentEncodedPath = path
        }
        return components.string ?? fallback
    }
}
