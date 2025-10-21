//
//  LLMSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-15.
//

import ComposableArchitecture
import Foundation

@Reducer
struct LLMSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderDescriptor?
        var models: [String] = []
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
        case loadInitial(InitialPayload)
        case refreshModels(forceRefresh: Bool)
        case selectModel(String?)
        case validateSelection
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var provider: ProviderDescriptor?
        var snapshot: RoleSelectionSnapshot<LLMParams>?
    }

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage

    enum CancelID: Hashable {
        case llmList(UUID)
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .loadInitial(payload):
            let previousInstance = state.instanceId

            state.instanceId = payload.instanceId
            state.provider = payload.provider
            state.errorMessage = nil
            state.isLoading = false
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
            state.models = previousInstance == payload.instanceId ? state.models : []

            let snapshotSelection = payload.snapshot?.resourceID.nonEmpty
            state.selectedModel = snapshotSelection
            state.lastPersistedModel = snapshotSelection
            state.isSelectionValid = snapshotSelection != nil

            guard let instanceId = payload.instanceId, let provider = payload.provider else {
                state.isSelectionValid = false
                return .none
            }

            let shouldReload = previousInstance != payload.instanceId || state.models.isEmpty
            if shouldReload {
                state.isLoading = true
                return .merge(
                    runListModels(
                        instanceId: instanceId,
                        provider: provider,
                        forceRefresh: false
                    ),
                    .send(.validateSelection)
                )
            } else {
                return .send(.validateSelection)
            }

        case let .refreshModels(forceRefresh):
            guard let instanceId = state.instanceId, let provider = state.provider else {
                return .none
            }
            state.isLoading = true
            state.errorMessage = nil
            return runListModels(
                instanceId: instanceId,
                provider: provider,
                forceRefresh: forceRefresh
            )

        case let .selectModel(modelId):
            let sanitized = modelId?.nonEmpty
            state.selectedModel = sanitized
            state.pendingSelection = sanitized
            state.errorMessage = nil

            if let sanitized, !sanitized.isEmpty {
                state.missingPreviouslySelectedModel =
                    state.models.contains(sanitized) ? nil : sanitized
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

        case let .runtimeEvent(event):
            switch event {
            case let .progress(instanceId, isActive):
                guard instanceId == state.instanceId else { return .none }
                state.isLoading = isActive
                if isActive {
                    state.isSelectionValid = false
                    state.errorMessage = nil
                }
                return .none

            case let .error(instanceId, message):
                guard instanceId == state.instanceId else { return .none }
                state.errorMessage = message
                state.isLoading = false
                if state.pendingSelection != nil {
                    state.selectedModel = state.lastPersistedModel
                    state.pendingSelection = nil
                    state.missingPreviouslySelectedModel = nil
                }
                return .send(.validateSelection)

            case let .llmModelsListed(instanceId, models):
                guard instanceId == state.instanceId else { return .none }
                state.models = models
                state.isLoading = false
                state.errorMessage = nil

                if let pending = state.pendingSelection {
                    state.missingPreviouslySelectedModel =
                        models.contains(pending) ? nil : pending
                    return .send(.validateSelection)
                }

                if let selected = state.selectedModel?.nonEmpty {
                    state.missingPreviouslySelectedModel =
                        models.contains(selected) ? nil : selected
                    return .send(.validateSelection)
                }

                if let persisted = state.lastPersistedModel, models.contains(persisted) {
                    state.selectedModel = persisted
                    state.missingPreviouslySelectedModel = nil
                    return .send(.validateSelection)
                }

                guard let first = models.first else {
                    if let selected = state.selectedModel?.nonEmpty {
                        state.missingPreviouslySelectedModel = selected
                    } else {
                        state.missingPreviouslySelectedModel = nil
                    }
                    return .send(.validateSelection)
                }

                return .send(.selectModel(first))

            case let .llmModelSelected(instanceId, modelId):
                guard instanceId == state.instanceId else { return .none }
                let sanitized = modelId?.nonEmpty
                state.selectedModel = sanitized
                state.lastPersistedModel = sanitized
                state.pendingSelection = nil
                state.missingPreviouslySelectedModel = nil
                state.errorMessage = nil
                return .send(.validateSelection)

            default:
                return .none
            }
        }
    }

    private func runListModels(
        instanceId: UUID,
        provider: ProviderDescriptor,
        forceRefresh: Bool
    ) -> Effect<Action> {
        .run { send in
            await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: true)))
            do {
                let session = try await workflowSessions.resolveLLM(
                    WorkflowLLMSessionRequest(
                        descriptor: provider,
                        secretOverride: nil
                    )
                )
                let models = try await session.listModels()
                await send(
                    .runtimeEvent(
                        .llmModelsListed(
                            instanceId: instanceId,
                            models: models
                        )
                    )
                )
                await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: false)))
            } catch is CancellationError {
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
        .cancellable(id: CancelID.llmList(instanceId), cancelInFlight: true)
    }

    private func runSelectModel(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String
    ) -> Effect<Action> {
        .run { send in
            await workflowStorage.selections.apply(
                WorkflowSelectionWrite(
                    capability: .llm,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: .none,
                    clearParams: true
                )
            )
            await send(
                .runtimeEvent(
                    .llmModelSelected(
                        instanceId: instanceId,
                        modelId: modelId
                    )
                )
            )
        }
    }
}
