//
//  WhisperSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-14.
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct WhisperSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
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
        case task
        case sessionStateUpdated(SessionState)
        case loadInitial(InitialPayload)
        case refreshModelSupport
        case selectModel(String?)
        case applySelection
        case validateSelection
        case downloadModel
        case deleteModel
        case setDeleteConfirmation(Bool)
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var snapshot: RoleSelectionSnapshot<STTParams>?
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.setupSelection) var setupSelection
    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.WhisperSelectionFeature")

    enum CancelID: Hashable {
        case sttProbe(UUID)
        case sttDownload(UUID, String)
        case sessionObservation
        case selectionObservation
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .merge(
                SelectionObserver.observeSession(
                    capability: .stt,
                    capabilitySessions: capabilitySessions,
                    cancelID: CancelID.sessionObservation
                ) { .sessionStateUpdated($0) },
                SelectionObserver.observeSelection(
                    capability: .stt,
                    setupSelection: setupSelection,
                    cancelID: CancelID.selectionObservation,
                    makeSnapshot: { record in
                        RoleSelectionSnapshot(
                            instanceId: record.instanceId,
                            resourceID: record.resourceID,
                            params: STTParams.from(data: record.paramsJSON),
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

        case .loadInitial(let payload):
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

            var effect: Effect<Action> = .send(.validateSelection)

            if shouldReload {
                effect = .merge(runLoadModelSupport(instanceId: instanceId, provider: provider), effect)
            }

            if let previousInstance, previousInstance != payload.instanceId {
                effect = .merge(.cancel(id: CancelID.sttProbe(previousInstance)), effect)
            }

            return effect

        case .refreshModelSupport:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.isLoadingSupport = true
            state.errorMessage = nil
            return runLoadModelSupport(instanceId: instanceId, provider: provider)

        case .selectModel(let modelId):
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

        case .setDeleteConfirmation(let isPresented):
            state.showDeleteConfirmation = isPresented
            return .none

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                state.isLoadingSupport = progress.isActive
                if progress.isActive { state.errorMessage = nil }
                return .none

            case let .failed(_, error):
                state.errorMessage = error.message
                state.isLoadingSupport = false
                if state.isDownloading {
                    state.statusText = "Failed"
                    state.isDownloading = false
                    state.downloadFraction = nil
                }
                return .none

            case let .supportLoaded(_, support):
                state.modelSupport = support.value
                state.isLoadingSupport = false
                state.errorMessage = nil
                if state.selectedModel?.nonEmpty == nil, !support.value.defaultModel.isEmpty {
                    state.selectedModel = support.value.defaultModel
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

            case let .selectionEvaluated(_, validation):
                state.installedSize = validation.installedSize
                state.isSelectionValid = validation.isValid
                if !validation.isValid {
                    state.statusText = "Idle"
                }
                return .none

            case .downloadStarted(_, _):
                state.isDownloading = true
                state.downloadFraction = nil
                state.statusText = "Starting…"
                state.errorMessage = nil
                return .none

            case let .downloadProgress(_, progress):
                state.isDownloading = true
                state.downloadFraction = progress.fraction
                state.statusText = "Downloading… \(Int((progress.fraction * 100).rounded()))%"
                return .none

            case let .downloadFinished(_, result):
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Done"
                state.installedSize = result.installedSize
                return .none

            case .downloadCancelled(_, _):
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Cancelled"
                return .none

            case .modelDeleted(_, _):
                state.installedSize = 0
                state.isSelectionValid = false
                state.statusText = "Idle"
                return .none
            }
        }
    }

    private func runLoadModelSupport(instanceId: UUID, provider: ProviderSnapshot) -> Effect<Action> {
        .run { [instanceId] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            do {
                let support = try await setupSessions.runLoadModelSupport(provider)

                await send(.response(.supportLoaded(instanceId, .init(value: support))))
                await send(.response(.progress(instanceId, .init(isActive: false))))
            } catch is CancellationError {
                await send(.response(.progress(instanceId, .init(isActive: false))))
            } catch {
                await send(.response(.failed(instanceId, .init(message: error.localizedDescription))))
                await send(.response(.progress(instanceId, .init(isActive: false))))
            }
        }
        .cancellable(id: CancelID.sttProbe(instanceId), cancelInFlight: true)
    }

    private func runApplySelection(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { [logger] _ in
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("stt"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .stt,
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
                    "capability": .string("stt"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
        }
    }

    private func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action> {
        .run { send in
            guard let modelId, modelId.isEmpty == false else {
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: 0,
                                isValid: false
                            )
                        )
                    )
                )
                return
            }

            if let localURL = await storageClient.installables.localURL(.stt, providerKind, modelId) {
                let size = localURL.size()
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: size,
                                isValid: size > 0
                            )
                        )
                    )
                )
            } else {
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: 0,
                                isValid: false
                            )
                        )
                    )
                )
            }
        }
    }

    private func runDownload(instanceId: UUID, provider: ProviderSnapshot, modelId: String) -> Effect<Action> {
        .run { [instanceId] send in
            await send(.response(.downloadStarted(instanceId, .init())))
            do {
                let localURL = try await setupSessions.runDownloadModel(
                    provider,
                    modelId,
                    false,
                    { fraction in
                        Task {
                            await send(
                                .response(
                                    .downloadProgress(
                                        instanceId,
                                        .init(fraction: fraction)
                                    )
                                )
                            )
                        }
                    }
                )

                await storageClient.installables.edit(
                    StorageInstallableEdit(
                        capability: .stt,
                        kind: provider.kind,
                        resourceID: modelId,
                        localPath: localURL
                    )
                )

                let size = localURL.size()
                await send(.response(.downloadFinished(instanceId, .init(installedSize: size))))
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: size,
                                isValid: size > 0
                            )
                        )
                    )
                )
            } catch is CancellationError {
                await send(.response(.downloadCancelled(instanceId, .init())))
            } catch {
                await send(.response(.failed(instanceId, .init(message: error.localizedDescription))))
                await send(.response(.downloadCancelled(instanceId, .init())))
            }
        }
        .cancellable(id: CancelID.sttDownload(instanceId, modelId), cancelInFlight: true)
    }

    private func runDelete(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { [instanceId] send in
            let removed = await storageClient.installables.delete(
                StorageInstallableDelete(
                    capability: .stt,
                    kind: providerKind,
                    resourceID: modelId
                )
            )

            if removed {
                await send(.response(.modelDeleted(instanceId, .init())))
            }

            await send(
                .response(
                    .selectionEvaluated(
                        instanceId,
                        .init(
                            installedSize: 0,
                            isValid: false
                        )
                    )
                )
            )
        }
    }
}

extension WhisperSelectionFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case supportLoaded(UUID, SupportLoaded)
        case selectionEvaluated(UUID, SelectionEvaluated)
        case downloadStarted(UUID, DownloadStarted)
        case downloadProgress(UUID, DownloadProgress)
        case downloadFinished(UUID, DownloadFinished)
        case downloadCancelled(UUID, DownloadCancelled)
        case modelDeleted(UUID, ModelDeleted)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .supportLoaded(instanceId, _):
                return instanceId
            case let .selectionEvaluated(instanceId, _):
                return instanceId
            case let .downloadStarted(instanceId, _):
                return instanceId
            case let .downloadProgress(instanceId, _):
                return instanceId
            case let .downloadFinished(instanceId, _):
                return instanceId
            case let .downloadCancelled(instanceId, _):
                return instanceId
            case let .modelDeleted(instanceId, _):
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

    struct SupportLoaded: Equatable {
        var value: STTModelSupport
    }

    struct SelectionEvaluated: Equatable {
        var installedSize: Int64
        var isValid: Bool
    }

    struct DownloadStarted: Equatable {}

    struct DownloadProgress: Equatable {
        var fraction: Double
    }

    struct DownloadFinished: Equatable {
        var installedSize: Int64
    }

    struct DownloadCancelled: Equatable {}

    struct ModelDeleted: Equatable {}
}
