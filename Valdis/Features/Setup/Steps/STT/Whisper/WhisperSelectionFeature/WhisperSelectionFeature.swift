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
        var isSelectionValid: Bool = false
        var isLoadingSupport: Bool = false
        var isDownloading: Bool = false
        var downloadFraction: Double?
        var activeDownload: DownloadContext?
        var statusText: String = "Idle"
        var errorMessage: String?
        var showDeleteConfirmation: Bool = false
        var pendingAutoApplyDefault: Bool = false
        var languageOptions: [LanguageOption] = WhisperSelectionFeature.languageOptions
        var selectedLanguageCode: String = ""
        var sharedLanguageCode: String?

        var supportedModels: [String] { modelSupport.supportedModels }
        var recommendedModel: String {
            WhisperSelectionFeature.recommendedModel(
                supportedModels: modelSupport.supportedModels,
                languageCode: sharedLanguageCode ?? selectedLanguageCode.nonEmpty
            )
        }
        var invalidSelection: Bool {
            guard let model = selectedModel, !model.isEmpty else { return false }
            return supportedModels.contains(model) == false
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
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case sharedLanguageUpdated(String?)
        case refreshModelSupport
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
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .none

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                var effects: [Effect<Action>] = []
                let supportFromInventory = Self.support(from: sessionState.inventory)
                let providerMatches = state.provider?.id == sessionState.provider?.id

                if
                    providerMatches,
                    sessionState.phase == .failed,
                    let instanceId = state.instanceId
                {
                    let message = sessionState.failure?.displayMessage ?? "Failed to load Whisper models"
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

                if
                    sessionState.phase == .connected,
                    let supportFromInventory,
                    providerMatches,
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
            state.isSelectionValid = false
            state.errorMessage = nil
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
            state.errorMessage = nil
            state.isLoadingSupport = true
            let phase = state.sessionState?.phase
            return requestModelSupportRefresh(instanceId: instanceId, sessionPhase: phase)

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
                if progress.isActive { state.errorMessage = nil }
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
                state.errorMessage = nil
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
                state.installedSize = validation.installedSize
                state.isSelectionComplete = validation.isComplete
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
                state.isSelectionValid = false
                state.statusText = "Idle"
                return .none
            }
            }
        }
    }
}
