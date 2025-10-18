//
//  WhisperSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-14.
//

import ComposableArchitecture
import Foundation

struct WhisperSelectionFeature: Reducer {
    struct State: Equatable {
        var instanceId: UUID?
        var provider: STTProviderDescriptor?
        var modelSupport: STTModelSupport = .empty
        var selectedModel: String?
        var installedSize: Int64 = 0
        var isSelectionValid: Bool = false
        var isLoadingSupport: Bool = false
        var isDownloading: Bool = false
        var downloadFraction: Double?
        var statusText: String = "Idle"
        var errorMessage: String?
        var showDeleteConfirmation: Bool = false
        var pendingAutoApplyDefault: Bool = false

        var supportedModels: [String] { modelSupport.supportedModels }
        var defaultModel: String { modelSupport.defaultModel }
        var invalidSelection: Bool {
            guard let model = selectedModel, !model.isEmpty else { return false }
            return supportedModels.contains(model) == false
        }

        var percentText: String {
            guard let fraction else { return "0%" }
            return "\(Int((fraction * 100).rounded()))%"
        }
    }

    enum Action: Equatable {
        case loadInitial(InitialPayload)
        case refreshModelSupport
        case selectModel(String?)
        case applySelection
        case validateSelection
        case downloadModel
        case deleteModel
        case setDeleteConfirmation(Bool)
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var provider: STTProviderDescriptor?
        var snapshot: RoleSelectionSnapshot<STTParams>?
    }

    @Dependency(\.workflowRuntime) var workflowRuntime

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .loadInitial(payload):
            let previousInstance = state.instanceId

            state.instanceId = payload.instanceId
            state.provider = payload.provider
            state.selectedModel = payload.snapshot?.resourceID?.nonEmpty
            state.installedSize = 0
            state.isSelectionValid = false
            state.errorMessage = nil
            state.statusText = "Idle"
            state.downloadFraction = nil
            state.isDownloading = false
            state.showDeleteConfirmation = false
            state.pendingAutoApplyDefault = (payload.snapshot?.resourceID?.nonEmpty == nil)

            if previousInstance != payload.instanceId {
                state.modelSupport = .empty
            }

            guard let instanceId = payload.instanceId, let provider = payload.provider else {
                state.isLoadingSupport = false
                return .none
            }

            let shouldReload = previousInstance != payload.instanceId || state.supportedModels.isEmpty
            if shouldReload {
                state.isLoadingSupport = true
            }

            var effects: [Effect<Action>] = []
            if shouldReload {
                effects.append(runLoadModelSupport(instanceId: instanceId, provider: provider))
            }

            effects.append(.send(.validateSelection))
            return .merge(effects)

        case .refreshModelSupport:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.isLoadingSupport = true
            state.errorMessage = nil
            return runLoadModelSupport(instanceId: instanceId, provider: provider)

        case let .selectModel(modelId):
            state.selectedModel = modelId?.nonEmpty
            state.errorMessage = nil
            state.pendingAutoApplyDefault = false

            guard let instanceId = state.instanceId, let provider = state.provider else {
                state.isSelectionValid = false
                state.installedSize = 0
                return .none
            }

            guard let model = state.selectedModel else {
                state.isSelectionValid = false
                state.installedSize = 0
                return .none
            }

            return .merge(
                runApplySelection(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    modelId: model
                ),
                .send(.validateSelection)
            )

        case .applySelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            return runApplySelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: model
            )

        case .validateSelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            return runValidateSelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: state.selectedModel
            )

        case .downloadModel:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            state.errorMessage = nil
            return runDownload(
                instanceId: instanceId,
                provider: provider,
                modelId: model
            )

        case .deleteModel:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            state.showDeleteConfirmation = false
            return runDelete(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: model
            )

        case let .setDeleteConfirmation(isPresented):
            state.showDeleteConfirmation = isPresented
            return .none

        case let .runtimeEvent(event):
            switch event {
            case let .progress(instanceId, isActive):
                guard instanceId == state.instanceId else { return .none }
                state.isLoadingSupport = isActive
                if isActive { state.errorMessage = nil }
                return .none

            case let .error(instanceId, message):
                guard instanceId == state.instanceId else { return .none }
                state.errorMessage = message
                state.isLoadingSupport = false
                if state.isDownloading {
                    state.statusText = "Failed"
                    state.isDownloading = false
                    state.downloadFraction = nil
                }
                return .none

            case .ttsLanguagesListed, .ttsVoicesListed, .ttsLanguageSelected, .ttsVoiceSelected, .ttsSelectionValidated:
                return .none

            case let .sttModelSupportLoaded(instanceId, support):
                guard instanceId == state.instanceId else { return .none }
                state.modelSupport = support
                state.isLoadingSupport = false
                state.errorMessage = nil
                if state.selectedModel?.nonEmpty == nil, !support.defaultModel.isEmpty {
                    state.selectedModel = support.defaultModel
                }

                if state.pendingAutoApplyDefault, let model = state.selectedModel, !model.isEmpty {
                    state.pendingAutoApplyDefault = false
                    return .concatenate(
                        .send(.applySelection),
                        .send(.validateSelection)
                    )
                }

                if state.selectedModel != nil {
                    return .send(.validateSelection)
                }

                return .none

            case let .sttSelectionValidated(instanceId, installedSize, isValid):
                guard instanceId == state.instanceId else { return .none }
                state.installedSize = installedSize
                state.isSelectionValid = isValid
                if !isValid {
                    state.statusText = "Idle"
                }
                return .none

            case let .sttDownloadStarted(instanceId):
                guard instanceId == state.instanceId else { return .none }
                state.isDownloading = true
                state.downloadFraction = nil
                state.statusText = "Starting…"
                state.errorMessage = nil
                return .none

            case let .sttDownloadProgress(instanceId, fraction):
                guard instanceId == state.instanceId else { return .none }
                state.isDownloading = true
                state.downloadFraction = fraction
                state.statusText = "Downloading… \(Int((fraction * 100).rounded()))%"
                return .none

            case let .sttDownloadFinished(instanceId, installedSize):
                guard instanceId == state.instanceId else { return .none }
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Done"
                state.installedSize = installedSize
                return .none

            case let .sttDownloadCancelled(instanceId):
                guard instanceId == state.instanceId else { return .none }
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Cancelled"
                return .none

            case let .sttModelDeleted(instanceId):
                guard instanceId == state.instanceId else { return .none }
                state.installedSize = 0
                state.isSelectionValid = false
                state.statusText = "Idle"
                return .none
            }
        }
    }

    private func runLoadModelSupport(instanceId: UUID, provider: STTProviderDescriptor) -> Effect<Action> {
        .run { send in
            let events = await workflowRuntime.run(
                .stt(
                    .loadModelSupport(
                        .init(
                            instanceId: instanceId,
                            provider: provider
                        )
                    )
                )
            )
            for await event in events {
                await send(.runtimeEvent(event))
            }
        }
    }

    private func runApplySelection(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { send in
            let events = await workflowRuntime.run(
                .stt(
                    .applySelection(
                        .init(
                            instanceId: instanceId,
                            providerKind: providerKind,
                            modelId: modelId
                        )
                    )
                )
            )
            for await event in events {
                await send(.runtimeEvent(event))
            }
        }
    }

    private func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action> {
        .run { send in
            let events = await workflowRuntime.run(
                .stt(
                    .validateSelection(
                        .init(
                            instanceId: instanceId,
                            providerKind: providerKind,
                            modelId: modelId
                        )
                    )
                )
            )
            for await event in events {
                await send(.runtimeEvent(event))
            }
        }
    }

    private func runDownload(instanceId: UUID, provider: STTProviderDescriptor, modelId: String) -> Effect<Action> {
        .run { send in
            let events = await workflowRuntime.run(
                .stt(
                    .downloadModel(
                        .init(
                            instanceId: instanceId,
                            provider: provider,
                            modelId: modelId
                        )
                    )
                )
            )
            for await event in events {
                await send(.runtimeEvent(event))
            }
        }
    }

    private func runDelete(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { send in
            let events = await workflowRuntime.run(
                .stt(
                    .deleteModel(
                        .init(
                            instanceId: instanceId,
                            providerKind: providerKind,
                            modelId: modelId
                        )
                    )
                )
            )
            for await event in events {
                await send(.runtimeEvent(event))
            }
        }
    }
}

private extension String {
    var nonEmpty: String? {
        guard !isEmpty else { return nil }
        return self
    }
}
