import ComposableArchitecture
import Foundation
import Logging
import TTSKit

extension TTSSelectionFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            let voices = sessionState.inventory.compactMap(\.voice)
            var effects: [Effect<Action>] = []
            let providerMatches = state.provider?.id == sessionState.provider?.id
    
            if
                providerMatches,
                sessionState.phase == .failed,
                let instanceId = state.instanceId
            {
                let message = sessionState.failure?.displayMessage ?? "Failed to load voices"
                effects.append(
                    .send(
                        .response(
                            .failed(
                                .init(instanceId: instanceId, message: message)
                            )
                        )
                    )
                )
            } else if providerMatches, sessionState.phase == .connected {
                state.error = nil
            }
    
            if sessionState.phase == .connected {
                guard providerMatches else {
                    logger.debug(
                        "tts_inventory_skipped_provider_mismatch",
                        metadata: [
                            "session_provider": .string(sessionState.provider?.id.uuidString ?? "nil"),
                            "entry_provider": .string(state.provider?.id.uuidString ?? "nil")
                        ]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
                guard let instanceId = state.instanceId else {
                    logger.debug(
                        "tts_inventory_skipped_missing_instance",
                        metadata: [
                            "session_provider": .string(sessionState.provider?.id.uuidString ?? "nil")
                        ]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
                guard voices.isEmpty == false else {
                    logger.debug(
                        "tts_inventory_skipped_empty",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
    
                effects.append(
                    .send(
                        .response(
                            .voicesUpdated(
                                .init(instanceId: instanceId, items: voices)
                            )
                        )
                    )
                )
            }
    
            return effects.isEmpty ? .none : .merge(effects)
    
        case let .capabilityEntryUpdated(entry):
            let previousInstanceId = state.instanceId
            let previousModelID = state.selectedModelID
            let selection = entry.selection
            let nextInstanceId = selection?.instanceId
            let previousDownload = state.activeDownload

            state.provider = entry.provider
            state.instanceId = nextInstanceId
            if let selection {
                let snapshot = RoleSelectionSnapshot(
                    instanceId: selection.instanceId,
                    resourceID: selection.resourceID,
                    params: TTSParams.from(data: selection.paramsJSON),
                    updatedAt: selection.updatedAt
                )
                state.updateSelection(from: snapshot)
            } else {
                state.selectedModelID = nil
                state.selectedVoiceID = nil
            }
            if state.isTtsKitProvider == false {
                state.selectedModelID = nil
            } else if state.selectedModelID?.nonEmpty == nil {
                state.selectedModelID = TTSModelVariant.defaultForCurrentPlatform.rawValue
            }

            state.error = nil
            if previousInstanceId != nextInstanceId {
                state.voices = []
            }
            let didModelChange = previousModelID != state.selectedModelID
            if previousInstanceId != nextInstanceId || didModelChange {
                state.installedSize = 0
                state.isSelectionComplete = false
                state.isDownloading = false
                state.downloadFraction = nil
                state.activeDownload = nil
            }
            state.showDeleteConfirmation = false
    
            if let nextInstanceId {
                logger.debug(
                    "tts_instance_updated",
                    metadata: [
                        "previous": .string(previousInstanceId?.uuidString ?? "nil"),
                        "next": .string(nextInstanceId.uuidString)
                    ]
                )
            } else {
                logger.debug(
                    "tts_instance_cleared",
                    metadata: [
                        "previous": .string(previousInstanceId?.uuidString ?? "nil")
                    ]
                )
            }
    
            guard nextInstanceId != nil else {
                state.voices = []
                state.isBusy = false
                state.isSelectionValid = false
                state.installedSize = 0
                state.isSelectionComplete = false
                state.isDownloading = false
                state.downloadFraction = nil

                var effects: [Effect<Action>] = [.send(.validateSelection)]
                if let previousInstanceId {
                    effects.append(.cancel(id: CancelID.ttsVoices(previousInstanceId)))
                }
                if let previousDownload {
                    effects.append(
                        runCancelDownload(
                            instanceId: previousDownload.instanceId,
                            modelId: previousDownload.modelId
                        )
                    )
                }
                return .merge(effects)
            }

            state.isBusy = state.voices.isEmpty

            var effects: [Effect<Action>] = [
                .send(.validateSelection)
            ]
            if let replayEffect = replayVoicesIfAvailable(state: &state) {
                effects.append(replayEffect)
            }
            if state.isTtsKitProvider, let provider = state.provider {
                effects.append(
                    runEvaluateProvisioning(
                        instanceId: nextInstanceId!,
                        providerKind: provider.kind,
                        modelId: state.modelID
                    )
                )
            }

            if let previousInstanceId, previousInstanceId != nextInstanceId {
                effects.append(.cancel(id: CancelID.ttsVoices(previousInstanceId)))
            }
            if let previousDownload, previousInstanceId != nextInstanceId {
                effects.append(
                    runCancelDownload(
                        instanceId: previousDownload.instanceId,
                        modelId: previousDownload.modelId
                    )
                )
            }

            if let unsupported = state.unsupportedLanguageError {
                state.error = unsupported
                state.isSelectionValid = false
            }

            return .merge(effects)

        case let .sharedLanguageUpdated(languageCode):
            let normalized = languageCode?.nonEmpty ?? AppSettingsFeature.defaultLanguageCode()
            let didChange = state.languageCode != normalized
            state.languageCode = normalized
            var effects: [Effect<Action>] = []
            if let unsupported = state.unsupportedLanguageError {
                state.error = unsupported
                state.isSelectionValid = false
            }
            effects.append(.send(.validateSelection))

            guard didChange else { return .merge(effects) }

            guard
                let instanceId = state.instanceId,
                let provider = state.provider,
                let voiceId = state.selectedVoiceID
            else {
                if state.selectedVoiceID == nil,
                   let defaultVoice = state.voicesForSelectedLanguage.first ?? state.voices.first {
                    state.selectedVoiceID = defaultVoice.id
                    state.isSelectionValid = state.hasValidSelection
                    effects.append(.send(.applySelection))
                }
                return .merge(effects)
            }

            effects.append(
                runApplySelection(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    voiceID: voiceId,
                    modelID: state.isTtsKitProvider ? state.modelID : nil
                )
            )
            return .merge(effects)
    
        case .refreshVoices:
            guard let instanceId = state.instanceId else { return .none }
            state.error = nil
            state.isBusy = true
            return requestVoiceRefresh(instanceId: instanceId)

        case let .selectModel(modelID):
            guard state.isTtsKitProvider else { return .none }
            let normalizedModelID = modelID?.nonEmpty
            guard normalizedModelID != state.selectedModelID else { return .none }
            let previousDownload = state.activeDownload
            state.selectedModelID = normalizedModelID
            state.installedSize = 0
            state.isSelectionComplete = false
            state.isDownloading = false
            state.downloadFraction = nil
            state.activeDownload = nil
            state.error = nil

            guard let instanceId = state.instanceId, let provider = state.provider else {
                return .send(.validateSelection)
            }

            var effects: [Effect<Action>] = []
            if let previousDownload, previousDownload.modelId != state.modelID {
                effects.append(
                    runCancelDownload(
                        instanceId: previousDownload.instanceId,
                        modelId: previousDownload.modelId
                    )
                )
            }
            effects.append(
                runApplySelection(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    voiceID: state.selectedVoiceID,
                    modelID: state.modelID
                )
            )
            effects.append(
                runEvaluateProvisioning(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    modelId: state.modelID
                )
            )
            effects.append(.send(.validateSelection))
            return .merge(effects)
    
        case .selectVoice(let voiceID):
            state.selectedVoiceID = voiceID?.nonEmpty
            state.isSelectionValid = state.hasValidSelection

            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedVoiceID = state.selectedVoiceID

            return .merge(
                runSelectVoice(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    voiceID: selectedVoiceID,
                    modelID: state.isTtsKitProvider ? state.modelID : nil
                ),
                .send(.validateSelection)
            )
    
        case .validateSelection:
            let isValid = state.hasValidSelection && (state.isTtsKitProvider == false || state.isModelInstalled)
            state.isSelectionValid = isValid
    
            guard let instanceId = state.instanceId else { return .none }
    
            return .send(
                .response(
                    .validationUpdated(
                        .init(
                            instanceId: instanceId,
                            isValid: isValid
                        )
                    )
                )
            )
    
        case .applySelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedVoiceID = state.selectedVoiceID

            return runApplySelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                voiceID: selectedVoiceID,
                modelID: state.isTtsKitProvider ? state.modelID : nil
            )

        case .downloadModel:
            guard state.isTtsKitProvider else { return .none }
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.error = nil
            return runDownloadModel(
                instanceId: instanceId,
                provider: provider,
                modelId: state.modelID
            )

        case .cancelDownload:
            guard state.isTtsKitProvider else { return .none }
            guard let activeDownload = state.activeDownload else { return .none }
            return runCancelDownload(
                instanceId: activeDownload.instanceId,
                modelId: activeDownload.modelId
            )

        case .deleteModel:
            guard state.isTtsKitProvider else { return .none }
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.showDeleteConfirmation = false
            return runDeleteModel(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: state.modelID
            )

        case .setDeleteConfirmation(let isPresented):
            state.showDeleteConfirmation = isPresented
            return .none
    
        case let .response(response):
            switch response {
            case let .progress(progress):
                guard state.instanceId == progress.instanceId else {
                    logger.debug(
                        "tts_progress_dropped",
                        metadata: [
                            "progressInstance": .string(progress.instanceId.uuidString),
                            "currentInstance": .string(state.instanceId?.uuidString ?? "nil"),
                            "isActive": .string(progress.isActive.description)
                        ]
                    )
                    return .none
                }
                logger.debug(
                    "tts_progress_update",
                    metadata: [
                        "instanceId": .string(progress.instanceId.uuidString),
                        "isActive": .string(progress.isActive.description)
                    ]
                )
                state.isBusy = progress.isActive
                logger.debug(
                    "tts_state_busy_set",
                    metadata: [
                        "isBusy": .string(state.isBusy.description),
                        "voiceCount": .string("\(state.voices.count)")
                    ]
                )
                if progress.isActive { state.error = nil }
                return .none
    
            case let .failed(error):
                guard state.instanceId == error.instanceId else { return .none }
                state.error = error.message
                state.isBusy = false
                return .none
    
            case let .voicesUpdated(voices):
                guard state.instanceId == voices.instanceId else { return .none }
                state.voices = voices.items
                state.isBusy = false
                state.isSelectionValid = state.hasValidSelection
                logger.debug(
                    "tts_voices_updated",
                    metadata: [
                        "voiceCount": .string("\(state.voices.count)"),
                        "isBusy": .string(state.isBusy.description)
                    ]
                )
                return .send(.validateSelection)
    
            case let .voicePersisted(voice):
                guard state.instanceId == voice.instanceId else { return .none }
                state.selectedVoiceID = voice.id
                state.isSelectionValid = state.hasValidSelection
                return .none
    
            case let .validationUpdated(validation):
                guard state.instanceId == validation.instanceId else { return .none }
                state.isSelectionValid = validation.isValid
                return .none

            case let .provisioningEvaluated(provisioning):
                guard state.instanceId == provisioning.instanceId else { return .none }
                guard provisioning.modelId == nil || provisioning.modelId == state.modelID else { return .none }
                state.installedSize = provisioning.installedSize
                state.isSelectionComplete = provisioning.isComplete
                if provisioning.isComplete == false {
                    state.downloadFraction = nil
                }
                return .send(.validateSelection)

            case let .downloadStarted(download):
                guard state.instanceId == download.instanceId else { return .none }
                guard download.modelId == state.modelID else { return .none }
                state.isDownloading = true
                state.downloadFraction = 0
                state.activeDownload = .init(instanceId: download.instanceId, modelId: download.modelId)
                state.error = nil
                return .none

            case let .downloadProgress(progress):
                guard state.instanceId == progress.instanceId else { return .none }
                guard progress.modelId == state.modelID else { return .none }
                state.isDownloading = true
                state.downloadFraction = progress.fraction
                return .none

            case let .downloadFinished(download):
                guard state.instanceId == download.instanceId else { return .none }
                guard download.modelId == state.modelID else { return .none }
                state.isDownloading = false
                state.downloadFraction = nil
                state.activeDownload = nil
                state.installedSize = download.installedSize
                state.error = nil
                return .none

            case let .downloadCancelled(cancel):
                guard state.instanceId == cancel.instanceId else { return .none }
                guard cancel.modelId == state.modelID || state.activeDownload?.modelId == cancel.modelId else { return .none }
                state.isDownloading = false
                state.downloadFraction = nil
                state.activeDownload = nil
                return .none

            case let .modelDeleted(deleted):
                guard state.instanceId == deleted.instanceId else { return .none }
                state.installedSize = 0
                state.isSelectionComplete = false
                state.downloadFraction = nil
                state.activeDownload = nil
                return .send(.validateSelection)
            }
        }
    }
}
