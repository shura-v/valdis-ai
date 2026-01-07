//
//  LLMSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-15.
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct LLMSelectionFeature {
    @ObservableState
    struct State: Equatable {
        static let minContextBudgetTokens = 4_000
        static let maxContextBudgetTokens = 250_000
        static let contextBudgetStep = 1000
        static let minOutputTokens = LLMParams.minMaxOutputTokens
        static let defaultOutputTokens = LLMParams.defaultMaxOutputTokens
        static let maxOutputTokens = LLMParams.maxOutputTokensCap
        static let outputTokensStep = LLMParams.outputTokensStep

        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
        var models: [CapabilityInventoryItem] = []
        var selectedModel: String?
        var missingPreviouslySelectedModel: String?
        var isLoading: Bool = false
        var errorMessage: String?
        var isSelectionValid: Bool = false
        var lastPersistedModel: String?
        var pendingSelection: String?
        var params: LLMParams = LLMParams()
        var currentSelection: String { selectedModel ?? "" }

        var showsContextControls: Bool {
            guard let kind = provider?.kind else { return false }
            return kind == .ollama || kind == .openAICompatible || kind == .anthropic
        }

        var contextSliderValue: Int {
            LLMSelectionFeature.sanitizeContextBudgetTokens(params.contextBudgetTokens ?? Self.minContextBudgetTokens)
        }

        var contextLengthDisplay: String {
            let kValue = Double(contextSliderValue) / 1_000.0
            let isFractional = kValue.rounded(.down) != kValue
            return String(format: isFractional ? "%.2fk" : "%.0fk", kValue)
        }

        var isContextSliderEnabled: Bool {
            showsContextControls && instanceId != nil && !isLoading
        }

        var outputTokensSliderValue: Int {
            LLMSelectionFeature.sanitizeMaxOutputTokens(
                params.maxOutputTokens ?? Self.defaultOutputTokens,
                contextBudgetTokens: contextSliderValue
            )
        }

        var outputTokensMax: Int {
            LLMSelectionFeature.maxOutputCeiling(for: contextSliderValue)
        }

        var isOutputSliderEnabled: Bool {
            showsContextControls && instanceId != nil && !isLoading
        }
    }

    static func sanitizeContextBudgetTokens(_ value: Int) -> Int {
        let clamped = max(State.minContextBudgetTokens, min(value, State.maxContextBudgetTokens))
        let remainder = clamped % State.contextBudgetStep
        return clamped - remainder
    }

    private static func maxOutputCeiling(for contextBudgetTokens: Int) -> Int {
        let available = max(State.minOutputTokens, contextBudgetTokens - LLMParams.outputTokensHeadroom)
        return min(State.maxOutputTokens, available)
    }

    private static func sanitizeMaxOutputTokens(
        _ value: Int,
        contextBudgetTokens: Int
    ) -> Int {
        let clamped = max(
            State.minOutputTokens,
            min(value, maxOutputCeiling(for: contextBudgetTokens))
        )
        let remainder = clamped % State.outputTokensStep
        return clamped - remainder
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case refreshModels(forceRefresh: Bool)
        case selectModel(String?)
        case updateContextBudgetTokens(Int)
        case commitContextBudgetTokens
        case updateMaxOutputTokens(Int)
        case commitMaxOutputTokens
        case validateSelection
        case response(Response)
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.LLMSelectionFeature")

    enum CancelID: Hashable {
        case inventoryRefresh(UUID)
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .none

        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            var effects: [Effect<Action>] = []

            let providerMatches = state.provider?.id == sessionState.provider?.id
            if
                providerMatches,
                sessionState.phase == .failed,
                let instanceId = state.instanceId
            {
                let message = sessionState.failure?.displayMessage ?? "Failed to refresh models"
                effects.append(
                    .send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: message)
                            )
                        )
                    )
                )
            } else if providerMatches, sessionState.phase == .connected {
                state.errorMessage = nil
            }

            if sessionState.phase == .connected {
                guard providerMatches else {
                    logger.debug(
                        "llm_inventory_skipped_provider_mismatch",
                        metadata: [
                            "session_provider": .string(sessionState.provider?.id.uuidString ?? "nil"),
                            "entry_provider": .string(state.provider?.id.uuidString ?? "nil")
                        ]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
                guard let instanceId = state.instanceId else {
                    logger.debug(
                        "llm_inventory_skipped_missing_instance",
                        metadata: [
                            "session_provider": .string(sessionState.provider?.id.uuidString ?? "nil")
                        ]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
                guard sessionState.inventory.isEmpty == false else {
                    logger.debug(
                        "llm_inventory_skipped_empty",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
                guard sessionState.inventory != state.models else {
                    logger.debug(
                        "llm_inventory_skipped_duplicate",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }

                effects.append(
                    .send(
                        .response(
                            .modelsLoaded(
                                instanceId,
                                .init(models: sessionState.inventory)
                            )
                        )
                    )
                )
            }

            return effects.isEmpty ? .none : .merge(effects)

        case let .capabilityEntryUpdated(entry):
            let previousInstance = state.instanceId
            let selection = entry.selection
            let nextInstance = selection?.instanceId
            state.instanceId = nextInstance
            state.provider = entry.provider
            state.errorMessage = nil
            state.isLoading = false
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
            state.params = LLMParams.from(data: selection?.paramsJSON) ?? LLMParams()
            switch entry.provider?.kind {
            case .ollama:
                state.params.contextBudgetTokens = state.params.contextBudgetTokens.map(Self.sanitizeContextBudgetTokens)
            case .apple:
                state.params.contextBudgetTokens = Self.sanitizeContextBudgetTokens(
                    ProviderDefaults.LLM.Apple.defaultContextBudgetTokens
                )
            default:
                break
            }
            state.params.maxOutputTokens = Self.sanitizeMaxOutputTokens(
                state.params.maxOutputTokens ?? State.defaultOutputTokens,
                contextBudgetTokens: state.contextSliderValue
            )
            if previousInstance != nextInstance {
                state.models = []
            }

            let selectedResource = selection?.resourceID.nonEmpty
            state.selectedModel = selectedResource
            state.lastPersistedModel = selectedResource
            state.isSelectionValid = selectedResource != nil

            let cancelPrevious: Effect<Action>
            if let previousInstance, previousInstance != nextInstance {
                cancelPrevious = .cancel(id: CancelID.inventoryRefresh(previousInstance))
            } else {
                cancelPrevious = .none
            }

            guard nextInstance != nil else {
                state.isSelectionValid = false
                return .merge(cancelPrevious, .send(.validateSelection))
            }

            let replayEffect = replayInventoryIfAvailable(state: &state)
            let validationEffect: Effect<Action>
            if let replayEffect {
                validationEffect = .concatenate(.send(.validateSelection), replayEffect)
            } else {
                validationEffect = .send(.validateSelection)
            }

            return .merge(cancelPrevious, validationEffect)

        case let .refreshModels(forceRefresh):
            guard forceRefresh else { return .none }
            guard let instanceId = state.instanceId else { return .none }
            state.errorMessage = nil
            state.isLoading = true
            return requestInventoryRefresh(instanceId: instanceId)

        case let .selectModel(modelId):
            let sanitized = modelId?.nonEmpty
            state.selectedModel = sanitized
            state.pendingSelection = sanitized
            state.errorMessage = nil

            if let sanitized, !sanitized.isEmpty {
                state.missingPreviouslySelectedModel =
                    state.models.contains(where: { $0.id == sanitized }) ? nil : sanitized
            } else {
                state.missingPreviouslySelectedModel = nil
            }

            guard let sanitized, let instanceId = state.instanceId, let provider = state.provider else {
                state.pendingSelection = nil
                return .send(.validateSelection)
            }

            return .merge(
                runSelectModel(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    modelId: sanitized,
                    params: state.params
                ),
                .send(.validateSelection)
            )

        case let .updateContextBudgetTokens(rawValue):
            guard state.showsContextControls else { return .none }
            let sanitized = Self.sanitizeContextBudgetTokens(rawValue)
            if state.params.contextBudgetTokens == sanitized {
                return .none
            }
            state.params.contextBudgetTokens = sanitized
            state.params.maxOutputTokens = Self.sanitizeMaxOutputTokens(
                state.params.maxOutputTokens ?? State.defaultOutputTokens,
                contextBudgetTokens: sanitized
            )
            return .none

        case .commitContextBudgetTokens:
            guard
                let instanceId = state.instanceId,
                let provider = state.provider,
                state.showsContextControls
            else {
                return .none
            }
            if state.params.contextBudgetTokens == nil {
                state.params.contextBudgetTokens = State.minContextBudgetTokens
            }
            return runPersistParams(
                instanceId: instanceId,
                providerKind: provider.kind,
                params: state.params
            )

        case let .updateMaxOutputTokens(rawValue):
            guard state.showsContextControls else { return .none }
            let sanitized = Self.sanitizeMaxOutputTokens(
                rawValue,
                contextBudgetTokens: state.contextSliderValue
            )
            if state.params.maxOutputTokens == sanitized {
                return .none
            }
            state.params.maxOutputTokens = sanitized
            return .none

        case .commitMaxOutputTokens:
            guard
                let instanceId = state.instanceId,
                let provider = state.provider,
                state.showsContextControls
            else {
                return .none
            }
            if state.params.contextBudgetTokens == nil {
                state.params.contextBudgetTokens = State.minContextBudgetTokens
            }
            state.params.maxOutputTokens = Self.sanitizeMaxOutputTokens(
                state.params.maxOutputTokens ?? State.defaultOutputTokens,
                contextBudgetTokens: state.contextSliderValue
            )
            return runPersistParams(
                instanceId: instanceId,
                providerKind: provider.kind,
                params: state.params
            )

        case .validateSelection:
            let hasSelection = state.selectedModel?.isEmpty == false
            state.isSelectionValid = hasSelection && !state.isLoading
            return .none

        case let .response(response):
            guard let instanceId = state.instanceId, instanceId == response.instanceId else {
                return .none
            }

            switch response {
            case let .progress(_, progress):
                state.isLoading = progress.isActive
                if progress.isActive {
                    state.isSelectionValid = false
                    state.errorMessage = nil
                }
                return .none

            case let .failed(_, error):
                state.errorMessage = error.message
                state.isLoading = false
                if state.pendingSelection != nil {
                    state.selectedModel = state.lastPersistedModel
                    state.pendingSelection = nil
                    state.missingPreviouslySelectedModel = nil
                }
                return .send(.validateSelection)

            case let .modelsLoaded(_, modelsLoaded):
                state.models = modelsLoaded.models
                state.isLoading = false
                state.errorMessage = nil

                if let pending = state.pendingSelection {
                    state.missingPreviouslySelectedModel =
                        modelsLoaded.models.contains(where: { $0.id == pending }) ? nil : pending
                    return .send(.validateSelection)
                }

                if let selected = state.selectedModel?.nonEmpty {
                    state.missingPreviouslySelectedModel =
                        modelsLoaded.models.contains(where: { $0.id == selected }) ? nil : selected
                    return .send(.validateSelection)
                }

                if let persisted = state.lastPersistedModel,
                   modelsLoaded.models.contains(where: { $0.id == persisted })
                {
                    state.selectedModel = persisted
                    state.missingPreviouslySelectedModel = nil
                    return .send(.validateSelection)
                }

                guard let first = modelsLoaded.models.first?.id else {
                    if let selected = state.selectedModel?.nonEmpty {
                        state.missingPreviouslySelectedModel = selected
                    } else {
                        state.missingPreviouslySelectedModel = nil
                    }
                    return .send(.validateSelection)
                }

                return .send(.selectModel(first))

            case let .selectionPersisted(_, selection):
                let sanitized = selection.modelId?.nonEmpty
                state.selectedModel = sanitized
                state.lastPersistedModel = sanitized
                state.pendingSelection = nil
                state.missingPreviouslySelectedModel = nil
                state.errorMessage = nil
                return .send(.validateSelection)
            }
        }
    }

    private func requestInventoryRefresh(instanceId: UUID) -> Effect<Action> {
        .run { [instanceId, capabilitySessions] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            await capabilitySessions.refreshInventory(.llm)
            await send(.response(.progress(instanceId, .init(isActive: false))))
        }
        .cancellable(id: CancelID.inventoryRefresh(instanceId), cancelInFlight: true)
    }

    private func replayInventoryIfAvailable(state: inout State) -> Effect<Action>? {
        guard
            let sessionState = state.sessionState,
            let sessionProviderId = sessionState.provider?.id,
            let entryProviderId = state.provider?.id,
            sessionProviderId == entryProviderId,
            let instanceId = state.instanceId,
            sessionState.inventory.isEmpty == false,
            sessionState.inventory != state.models
        else {
            return nil
        }

        return .send(
            .response(
                .modelsLoaded(
                    instanceId,
                    .init(models: sessionState.inventory)
                )
            )
        )
    }

    private func runPersistParams(
        instanceId: UUID,
        providerKind: ProviderKind,
        params: LLMParams
    ) -> Effect<Action> {
        .run { [instanceId, logger, storageClient] _ in
            logger.info(
                "selection_params_apply_requested",
                metadata: [
                    "capability": .string("llm"),
                    "instanceId": .string(instanceId.uuidString)
                ]
            )
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .llm,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: nil,
                    params: .llm(params),
                    clearParams: false
                )
            )
            logger.info(
                "selection_params_apply_completed",
                metadata: [
                    "capability": .string("llm"),
                    "instanceId": .string(instanceId.uuidString)
                ]
            )
        }
    }

    private func runSelectModel(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String,
        params: LLMParams
    ) -> Effect<Action> {
        .run { [instanceId, logger, storageClient] send in
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("llm"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .llm,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: .llm(params),
                    clearParams: false
                )
            )
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("llm"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
            await send(
                .response(
                    .selectionPersisted(
                        instanceId,
                        .init(modelId: modelId)
                    )
                )
            )
        }
    }
}

extension LLMSelectionFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case modelsLoaded(UUID, ModelsLoaded)
        case selectionPersisted(UUID, SelectionPersisted)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .modelsLoaded(instanceId, _):
                return instanceId
            case let .selectionPersisted(instanceId, _):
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

    struct ModelsLoaded: Equatable {
        var models: [CapabilityInventoryItem]
    }

    struct SelectionPersisted: Equatable {
        var modelId: String?
    }
}
