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
        var currentSelection: String { selectedModel ?? "" }
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case refreshModels(forceRefresh: Bool)
        case selectModel(String?)
        case validateSelection
        case response(Response)
    }

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.LLMSelectionFeature")

    enum CancelID: Hashable {
        case llmList(UUID)
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .none

        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            let inventoryEffect: Effect<Action>
            if
                sessionState.phase == .connected,
                let instanceId = state.instanceId,
                let providerId = state.provider?.id,
                sessionState.provider?.id == providerId,
                sessionState.inventory.isEmpty == false,
                sessionState.inventory != state.models
            {
                inventoryEffect = .send(
                    .response(
                        .modelsLoaded(
                            instanceId,
                            .init(models: sessionState.inventory)
                        )
                    )
                )
            } else {
                inventoryEffect = .none
            }

            let fetchEffect: Effect<Action> =
                sessionState.inventory.isEmpty
                ? synchronizeModelsIfReady(state: &state, forceRefresh: nil)
                : .none

            return .merge(inventoryEffect, fetchEffect)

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
            if previousInstance != nextInstance {
                state.models = []
            }

            let selectedResource = selection?.resourceID.nonEmpty
            state.selectedModel = selectedResource
            state.lastPersistedModel = selectedResource
            state.isSelectionValid = selectedResource != nil

            let cancelPrevious: Effect<Action>
            if let previousInstance, previousInstance != nextInstance {
                cancelPrevious = .cancel(id: CancelID.llmList(previousInstance))
            } else {
                cancelPrevious = .none
            }

            guard nextInstance != nil else {
                state.isSelectionValid = false
                return .merge(cancelPrevious, .send(.validateSelection))
            }

            return .merge(
                cancelPrevious,
                .send(.validateSelection),
                synchronizeModelsIfReady(state: &state, forceRefresh: nil)
            )

        case let .refreshModels(forceRefresh):
            state.errorMessage = nil
            return synchronizeModelsIfReady(
                state: &state,
                forceRefresh: forceRefresh
            )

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
                    modelId: sanitized
                ),
                .send(.validateSelection)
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

    private func synchronizeModelsIfReady(
        state: inout State,
        forceRefresh: Bool?
    ) -> Effect<Action> {
        guard
            let instanceId = state.instanceId,
            let entryProviderId = state.provider?.id,
            let sessionState = state.sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.id == entryProviderId
        else {
            return .none
        }

        state.isLoading = true
        return runListModels(instanceId: instanceId, forceRefresh: forceRefresh ?? false)
    }

    private func runListModels(
        instanceId: UUID,
        forceRefresh: Bool
    ) -> Effect<Action> {
        .run { [instanceId] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            do {
                let models = try await setupSessions.runListModels(
                    forceRefresh
                )
                await send(
                    .response(
                        .modelsLoaded(
                            instanceId,
                            .init(models: models)
                        )
                    )
                )
                await send(.response(.progress(instanceId, .init(isActive: false))))
            } catch is CancellationError {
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
        .cancellable(id: CancelID.llmList(instanceId), cancelInFlight: true)
    }

    private func runSelectModel(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String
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
                    params: .none,
                    clearParams: true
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
