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
        var models: [String] = []
        var selectedModel: String?
        var missingPreviouslySelectedModel: String?
        var isLoading: Bool = false
        var errorMessage: String?
        var isSelectionValid: Bool = false
        var lastPersistedModel: String?
        var pendingSelection: String?
        var autoReloadSuspended: Bool = false

        var currentSelection: String { selectedModel ?? "" }
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case loadInitial(InitialPayload)
        case refreshModels(forceRefresh: Bool)
        case selectModel(String?)
        case validateSelection
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var snapshot: RoleSelectionSnapshot<LLMParams>?
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.setupSelection) var setupSelection
    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.LLMSelectionFeature")

    enum CancelID: Hashable {
        case llmList(UUID)
        case sessionObservation
        case selectionObservation
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .merge(
                SelectionObserver.observeSession(
                    capability: .llm,
                    capabilitySessions: capabilitySessions,
                    cancelID: CancelID.sessionObservation
                ) { .sessionStateUpdated($0) },
                SelectionObserver.observeSelection(
                    capability: .llm,
                    setupSelection: setupSelection,
                    cancelID: CancelID.selectionObservation,
                    makeSnapshot: { record in
                        RoleSelectionSnapshot(
                            instanceId: record.instanceId,
                            resourceID: record.resourceID,
                            params: LLMParams.from(data: record.paramsJSON),
                            updatedAt: record.updatedAt
                        )
                    }
                ) { provider, snapshot in
                    .loadInitial(
                        .init(
                            instanceId: provider?.id ?? snapshot?.instanceId,
                            provider: provider,
                            snapshot: snapshot
                        )
                    )
                }
            )

        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            return .none

        case let .loadInitial(payload):
            let previousInstance = state.instanceId

            state.instanceId = payload.instanceId
            state.provider = payload.provider
            state.errorMessage = nil
            state.isLoading = false
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
            state.models = previousInstance == payload.instanceId ? state.models : []
            if previousInstance != payload.instanceId {
                state.autoReloadSuspended = false
            }

            let snapshotSelection = payload.snapshot?.resourceID.nonEmpty
            state.selectedModel = snapshotSelection
            state.lastPersistedModel = snapshotSelection
            state.isSelectionValid = snapshotSelection != nil

            let cancelPrevious: Effect<Action>
            if let previousInstance, previousInstance != payload.instanceId {
                cancelPrevious = .cancel(id: CancelID.llmList(previousInstance))
            } else {
                cancelPrevious = .none
            }

            guard let instanceId = payload.instanceId, let provider = payload.provider else {
                state.isSelectionValid = false
                return cancelPrevious
            }

            let wasSameInstance = previousInstance == payload.instanceId
            let shouldReload = previousInstance != payload.instanceId || state.models.isEmpty
            let isSuspended = wasSameInstance && state.autoReloadSuspended
            var effect: Effect<Action> = .send(.validateSelection)

            if shouldReload && isSuspended == false {
                state.isLoading = true
                effect = .merge(
                    runListModels(
                        instanceId: instanceId,
                        provider: provider,
                        forceRefresh: false
                    ),
                    effect
                )
            }

            return .merge(cancelPrevious, effect)

        case let .refreshModels(forceRefresh):
            guard let instanceId = state.instanceId, let provider = state.provider else {
                return .none
            }
            state.autoReloadSuspended = false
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
                state.autoReloadSuspended = true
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
                state.autoReloadSuspended = false

                if let pending = state.pendingSelection {
                    state.missingPreviouslySelectedModel =
                        modelsLoaded.models.contains(pending) ? nil : pending
                    return .send(.validateSelection)
                }

                if let selected = state.selectedModel?.nonEmpty {
                    state.missingPreviouslySelectedModel =
                        modelsLoaded.models.contains(selected) ? nil : selected
                    return .send(.validateSelection)
                }

                if let persisted = state.lastPersistedModel, modelsLoaded.models.contains(persisted) {
                    state.selectedModel = persisted
                    state.missingPreviouslySelectedModel = nil
                    return .send(.validateSelection)
                }

                guard let first = modelsLoaded.models.first else {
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

    private func runListModels(
        instanceId: UUID,
        provider: ProviderSnapshot,
        forceRefresh: Bool
    ) -> Effect<Action> {
        .run { [instanceId] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            do {
                let models = try await setupSessions.runListModels(
                    provider,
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
        .run { [instanceId, logger] send in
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
        var models: [String]
    }

    struct SelectionPersisted: Equatable {
        var modelId: String?
    }
}
