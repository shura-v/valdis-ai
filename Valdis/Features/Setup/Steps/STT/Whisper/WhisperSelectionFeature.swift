//
//  WhisperSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-14.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WhisperSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderDescriptor?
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
            guard let fraction = downloadFraction else { return "0%" }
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
        var provider: ProviderDescriptor?
        var snapshot: RoleSelectionSnapshot<STTParams>?
    }

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .loadInitial(payload):
            let previousInstance = state.instanceId

            state.instanceId = payload.instanceId
            state.provider = payload.provider
            state.selectedModel = payload.snapshot?.resourceID.nonEmpty
            state.installedSize = 0
            state.isSelectionValid = false
            state.errorMessage = nil
            state.statusText = "Idle"
            state.downloadFraction = nil
            state.isDownloading = false
            state.showDeleteConfirmation = false
            state.pendingAutoApplyDefault = (payload.snapshot?.resourceID.nonEmpty == nil)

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

            case .llmModelsListed, .llmModelSelected, .ttsLanguagesListed, .ttsVoicesListed, .ttsLanguageSelected, .ttsVoiceSelected, .ttsSelectionValidated:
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
            default:
                return .none
            }
        }
    }

    private func runLoadModelSupport(instanceId: UUID, provider: ProviderDescriptor) -> Effect<Action> {
        .run { send in
            await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: true)))
            do {
                var descriptor = provider
                descriptor.credentials = nil

                let session = try await workflowSessions.resolveSTT(
                    WorkflowSTTSessionRequest(descriptor: descriptor)
                )
                let support = try await session.loadModelSupport()

                await send(
                    .runtimeEvent(
                        .sttModelSupportLoaded(
                            instanceId: instanceId,
                            support: support
                        )
                    )
                )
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
    }

    private func runApplySelection(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { _ in
            await workflowStorage.selections.apply(
                WorkflowSelectionWrite(
                    capability: .stt,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: .none,
                    clearParams: true
                )
            )
        }
    }

    private func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action> {
        .run { send in
            guard let modelId, modelId.isEmpty == false else {
                await send(
                    .runtimeEvent(
                        .sttSelectionValidated(
                            instanceId: instanceId,
                            installedSize: 0,
                            isValid: false
                        )
                    )
                )
                return
            }

            if let localURL = await workflowStorage.installables.localURL(
                capability: .stt,
                kind: providerKind,
                resourceID: modelId
            ) {
                let size = localURL.size()
                await send(
                    .runtimeEvent(
                        .sttSelectionValidated(
                            instanceId: instanceId,
                            installedSize: size,
                            isValid: size > 0
                        )
                    )
                )
            } else {
                await send(
                    .runtimeEvent(
                        .sttSelectionValidated(
                            instanceId: instanceId,
                            installedSize: 0,
                            isValid: false
                        )
                    )
                )
            }
        }
    }

    private func runDownload(instanceId: UUID, provider: ProviderDescriptor, modelId: String) -> Effect<Action> {
        .run { send in
            await send(.runtimeEvent(.sttDownloadStarted(instanceId: instanceId)))
            do {
                var descriptor = provider
                descriptor.credentials = nil

                let session = try await workflowSessions.resolveSTT(
                    WorkflowSTTSessionRequest(descriptor: descriptor)
                )
                let localURL = try await session.download(
                    modelId,
                    useBackgroundSession: false,
                    onProgress: { fraction in
                        Task {
                            await send(
                                .runtimeEvent(
                                    .sttDownloadProgress(
                                        instanceId: instanceId,
                                        fraction: fraction
                                    )
                                )
                            )
                        }
                    }
                )

                await workflowStorage.installables.edit(
                    WorkflowInstallableEdit(
                        capability: .stt,
                        kind: provider.kind,
                        resourceID: modelId,
                        localPath: localURL
                    )
                )

                let size = localURL.size()
                await send(
                    .runtimeEvent(
                        .sttDownloadFinished(
                            instanceId: instanceId,
                            installedSize: size
                        )
                    )
                )
                await send(
                    .runtimeEvent(
                        .sttSelectionValidated(
                            instanceId: instanceId,
                            installedSize: size,
                            isValid: size > 0
                        )
                    )
                )
            } catch is CancellationError {
                await send(.runtimeEvent(.sttDownloadCancelled(instanceId: instanceId)))
            } catch {
                await send(
                    .runtimeEvent(
                        .error(
                            instanceId: instanceId,
                            message: error.localizedDescription
                        )
                    )
                )
                await send(.runtimeEvent(.sttDownloadCancelled(instanceId: instanceId)))
            }
        }
    }

    private func runDelete(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { send in
            let removed = await workflowStorage.installables.delete(
                WorkflowInstallableDelete(
                    capability: .stt,
                    kind: providerKind,
                    resourceID: modelId
                )
            )

            if removed {
                await send(.runtimeEvent(.sttModelDeleted(instanceId: instanceId)))
            }

            await send(
                .runtimeEvent(
                    .sttSelectionValidated(
                        instanceId: instanceId,
                        installedSize: 0,
                        isValid: false
                    )
                )
            )
        }
    }
}
