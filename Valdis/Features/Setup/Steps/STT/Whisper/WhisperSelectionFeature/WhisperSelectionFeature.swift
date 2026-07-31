//
//  WhisperSelectionFeature.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import Logging
import WhisperKit

@Reducer
struct WhisperSelectionFeature {
    struct LanguageOption: Equatable, Identifiable {
        var code: String
        var label: String

        var id: String { code }
    }

    static let languageOptions: [LanguageOption] = Self.makeLanguageOptions()
    @ObservableState
    struct State: Equatable {
        struct DownloadContext: Equatable {
            var instanceId: UUID
            var modelId: String
        }

        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
        var modelSupport: STTModelSupport = .empty
        var selectedModel: String?
        var installedSize: Int64 = 0
        var isSelectionComplete: Bool = false
        var selectedResourceHealth: SttResourceHealth?
        var isSelectionValid: Bool = false
        var isLoadingSupport: Bool = false
        var isDownloading: Bool = false
        var downloadFraction: Double?
        var activeDownload: DownloadContext?
        var statusText: String = "Idle"
        var errorMessage: String?
        var healthErrorMessage: String?
        var catalogErrorMessage: String?
        var showDeleteConfirmation: Bool = false
        var pendingAutoApplyDefault: Bool = false
        var languageOptions: [LanguageOption] = WhisperSelectionFeature.languageOptions
        var selectedLanguageCode: String = ""
        var sharedLanguageCode: String?

        var supportedModels: [String] {
            var models = modelSupport.supportedModels
            if selectedResourceHealth == .ready,
               let selectedModel,
               models.contains(selectedModel) == false {
                models.insert(selectedModel, at: 0)
            }
            return models
        }
        var recommendedModel: String {
            modelSupport.defaultModel
        }
        var invalidSelection: Bool {
            selectedModel?.isEmpty == false && selectedResourceHealth == .unavailable
        }

        var hasIncompleteDownload: Bool {
            installedSize > 0 && isSelectionComplete == false
        }

        var percentText: String {
            guard let fraction = downloadFraction else { return "0%" }
            return "\(Int((fraction * 100).rounded()))%"
        }
    }

    enum Action: Equatable {
        case task
        case installablesChanged
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case sharedLanguageUpdated(String?)
        case refreshModelSupport
        case retryModelAccess
        case selectModel(String?)
        case applySelection
        case validateSelection
        case downloadModel
        case cancelDownload
        case deleteModel
        case setDeleteConfirmation(Bool)
        case response(Response)
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.storageClient) var storageClient
    internal let logger = Logger(label: "Setup.WhisperSelectionFeature")

    enum CancelID: Hashable {
        case sttProbe(UUID)
        case sttDownload(UUID, String)
        case sttInstallables
        case sttInstallableHealth
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return observeInstallables()

            case .installablesChanged:
                guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
                guard let modelId = state.selectedModel, modelId.isEmpty == false else { return .none }
                return .concatenate(
                    .run { [capabilitySessions] _ in
                        await capabilitySessions.refreshSttHealth()
                    },
                    runValidateSelection(
                        instanceId: instanceId,
                        providerKind: provider.kind,
                        modelId: modelId
                    )
                )
                .cancellable(id: CancelID.sttInstallableHealth, cancelInFlight: true)

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                var effects: [Effect<Action>] = []
                let supportFromInventory = Self.support(from: sessionState.inventory)
                let providerMatches = state.provider?.id == sessionState.provider?.id

                guard providerMatches else { return .none }
                state.selectedResourceHealth = sessionState.selectedResourceHealth
                state.isSelectionValid = sessionState.selectedResourceHealth == .ready
                if sessionState.selectedResourceHealth == nil,
                   sessionState.phase == .failed {
                    state.healthErrorMessage = sessionState.failure?.displayMessage
                } else if sessionState.selectedResourceHealth != nil {
                    state.healthErrorMessage = nil
                }
                state.catalogErrorMessage = sessionState.catalogFailure?.userFacingMessage

                if
                    let supportFromInventory,
                    let instanceId = state.instanceId,
                    supportFromInventory != state.modelSupport
                {
                    effects.append(
                        .send(
                            .response(
                                .supportLoaded(
                                    instanceId,
                                    .init(value: supportFromInventory)
                                )
                            )
                        )
                    )
                } else if supportFromInventory == nil {
                    state.modelSupport = .empty
                    state.isLoadingSupport = false
                }

                return effects.isEmpty ? .none : .merge(effects)

            case let .capabilityEntryUpdated(entry):
            let previousInstance = state.instanceId
            let selection = entry.selection
            let nextInstance = selection?.instanceId
            let previousDownload = state.activeDownload

            state.instanceId = nextInstance
            state.provider = entry.provider
            state.selectedModel = selection?.resourceID.nonEmpty
            state.installedSize = 0
            state.isSelectionComplete = false
            state.selectedResourceHealth = nil
            state.isSelectionValid = false
            state.errorMessage = nil
            state.healthErrorMessage = nil
            state.catalogErrorMessage = nil
            state.statusText = "Idle"
            state.downloadFraction = nil
            state.isDownloading = false
            state.activeDownload = nil
            state.showDeleteConfirmation = false
            state.pendingAutoApplyDefault = (selection?.resourceID.nonEmpty == nil)
            if let sharedLanguage = state.sharedLanguageCode?.nonEmpty {
                state.selectedLanguageCode = sharedLanguage
            }
            let isSupported = state.languageOptions.contains(where: { $0.code == state.selectedLanguageCode })
            state.errorMessage = isSupported ? nil : "Language \"\(state.selectedLanguageCode)\" is not supported for Whisper."
            if isSupported == false {
                state.isSelectionValid = false
                return .none
            }

                if previousInstance != nextInstance {
                    state.modelSupport = .empty
                }

            guard let nextInstance else {
                state.isLoadingSupport = false
                return .none
            }

            state.isLoadingSupport = state.modelSupport.supportedModels.isEmpty

            var effect: Effect<Action> = .send(.validateSelection)

            if let previousInstance, previousInstance != nextInstance {
                effect = .merge(.cancel(id: CancelID.sttProbe(previousInstance)), effect)
            }
            if let previousDownload, previousInstance != nextInstance {
                effect = .merge(
                    runCancelDownload(
                        instanceId: previousDownload.instanceId,
                        modelId: previousDownload.modelId
                    ),
                    effect
                )
            }

            if let replayEffect = replayModelSupportIfAvailable(state: &state) {
                effect = .merge(effect, replayEffect)
            }

            return effect

        case let .sharedLanguageUpdated(languageCode):
            state.sharedLanguageCode = languageCode?.nonEmpty
            guard let sharedLanguage = state.sharedLanguageCode else { return .none }
            let resolvedLanguage: String
            if state.languageOptions.contains(where: { $0.code == sharedLanguage }) {
                resolvedLanguage = sharedLanguage
            } else {
                state.errorMessage = "Language \"\(sharedLanguage)\" is not supported for Whisper."
                state.isSelectionValid = false
                return .none
            }
            guard state.selectedLanguageCode != resolvedLanguage else { return .none }
            state.selectedLanguageCode = resolvedLanguage
            state.errorMessage = nil
            if state.selectedModel?.nonEmpty == nil {
                let recommended = state.recommendedModel
                if recommended.isEmpty == false {
                    state.selectedModel = recommended
                }
            }
            guard let instanceId = state.instanceId, let provider = state.provider else {
                return .send(.validateSelection)
            }
            guard let model = state.selectedModel, model.isEmpty == false else {
                return .send(.validateSelection)
            }
            return .merge(
                runApplySelection(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    modelId: model
                ),
                .send(.validateSelection)
            )

        case .refreshModelSupport:
            guard let instanceId = state.instanceId else { return .none }
            state.catalogErrorMessage = nil
            state.isLoadingSupport = true
            return requestModelSupportRefresh(instanceId: instanceId)

        case .retryModelAccess:
            state.healthErrorMessage = nil
            state.catalogErrorMessage = nil
            return .merge(
                .send(.validateSelection),
                .send(.refreshModelSupport)
            )

        case .selectModel(let modelId):
            state.selectedModel = modelId?.nonEmpty
            state.selectedResourceHealth = nil
            state.isSelectionValid = false
            state.errorMessage = nil
            state.healthErrorMessage = nil
            state.pendingAutoApplyDefault = false

            guard let instanceId = state.instanceId, let provider = state.provider else {
                state.installedSize = 0
                return .none
            }

            guard let model = state.selectedModel else {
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
            guard state.invalidSelection == false else { return .none }
            state.errorMessage = nil
            state.activeDownload = .init(instanceId: instanceId, modelId: model)
            return runDownload(
                instanceId: instanceId,
                provider: provider,
                modelId: model
            )

        case .cancelDownload:
            guard let active = state.activeDownload else { return .none }
            return runCancelDownload(
                instanceId: active.instanceId,
                modelId: active.modelId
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
                if progress.isActive { state.catalogErrorMessage = nil }
                return .none

            case .failed:
                state.isLoadingSupport = false
                state.errorMessage = "An error occurred while downloading."
                if state.isDownloading {
                    state.statusText = "Failed"
                    state.isDownloading = false
                    state.downloadFraction = nil
                }
                state.activeDownload = nil
                return .none

            case let .supportLoaded(_, support):
                state.modelSupport = support.value
                state.isLoadingSupport = false
                if state.selectedModel?.nonEmpty == nil {
                    let recommended = state.recommendedModel
                    if recommended.isEmpty == false {
                        state.selectedModel = recommended
                    }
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
                guard validation.modelID == state.selectedModel else { return .none }
                state.installedSize = validation.installedSize
                state.isSelectionComplete = validation.isComplete
                state.selectedResourceHealth = validation.health
                state.isSelectionValid = validation.health == .ready
                state.healthErrorMessage = validation.healthErrorMessage
                if state.selectedResourceHealth != .ready {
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
                state.activeDownload = nil
                return .none

            case .downloadCancelled(_, _):
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Cancelled"
                state.activeDownload = nil
                return .none

            case .modelDeleted(_, _):
                state.installedSize = 0
                state.isSelectionComplete = false
                state.selectedResourceHealth = nil
                state.isSelectionValid = false
                state.healthErrorMessage = nil
                state.statusText = "Idle"
                return .none
            }
            }
        }
    }
}
