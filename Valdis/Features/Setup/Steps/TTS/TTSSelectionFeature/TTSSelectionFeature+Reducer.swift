import ComposableArchitecture
import Foundation
import Logging

extension TTSSelectionFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .none
    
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
                guard voices != state.voices else {
                    logger.debug(
                        "tts_inventory_skipped_duplicate",
                        metadata: ["instanceId": .string(instanceId.uuidString)]
                    )
                    return effects.isEmpty ? .none : .merge(effects)
                }
    
                let languages = Self.extractLanguages(from: voices)
                effects.append(
                    .concatenate(
                        .send(
                            .response(
                                .languagesUpdated(
                                    .init(instanceId: instanceId, codes: languages)
                                )
                            )
                        ),
                        .send(
                            .response(
                                .voicesUpdated(
                                    .init(instanceId: instanceId, items: voices)
                                )
                            )
                        )
                    )
                )
            }
    
            return effects.isEmpty ? .none : .merge(effects)
    
        case let .capabilityEntryUpdated(entry):
            let previousInstanceId = state.instanceId
            let selection = entry.selection
            let nextInstanceId = selection?.instanceId
            var postSelectionEffects: [Effect<Action>] = []
    
            state.provider = entry.provider
            state.instanceId = nextInstanceId
            if let selection {
                let snapshot = RoleSelectionSnapshot(
                    instanceId: selection.instanceId,
                    resourceID: selection.resourceID,
                    languageCode: selection.languageCode,
                    params: TTSParams.from(data: selection.paramsJSON),
                    updatedAt: selection.updatedAt
                )
                state.updateSelection(from: snapshot)
            } else {
                state.selectedLanguage = nil
                state.selectedVoiceID = nil
            }
    
            if state.voices.isEmpty == false {
                let didMutate = state.coerceSelections()
                if didMutate {
                    postSelectionEffects.append(.send(.applySelection))
                }
            }
    
            state.error = nil
            if previousInstanceId != nextInstanceId {
                state.voices = []
                state.languages = []
            }
    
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
                state.languages = []
                state.isBusy = false
                state.isSelectionValid = false
    
                var effects: [Effect<Action>] = [.send(.validateSelection)]
                if let previousInstanceId {
                    effects.append(.cancel(id: CancelID.ttsVoices(previousInstanceId)))
                }
                return .merge(effects)
            }
    
            state.isSelectionValid = state.hasValidSelection
            state.isBusy = state.voices.isEmpty
    
            var effects: [Effect<Action>] = [
                .send(.validateSelection)
            ]
            effects.append(contentsOf: postSelectionEffects)
            if let replayEffect = replayVoicesIfAvailable(state: &state) {
                effects.append(replayEffect)
            }
    
            if let previousInstanceId, previousInstanceId != nextInstanceId {
                effects.append(.cancel(id: CancelID.ttsVoices(previousInstanceId)))
            }
    
            return .merge(effects)
    
        case .refreshLanguages:
            return .send(.refreshVoices)
    
        case .refreshVoices:
            guard let instanceId = state.instanceId else { return .none }
            state.error = nil
            state.isBusy = true
            return requestVoiceRefresh(instanceId: instanceId)
    
        case .selectLanguage(let language):
            state.selectedLanguage = language?.nonEmpty
            let didMutate = state.coerceSelections()
            state.isSelectionValid = state.hasValidSelection
    
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedLanguage = state.selectedLanguage
    
            var effects: [Effect<Action>] = [
                runSelectLanguage(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    languageCode: selectedLanguage
                ),
                .send(.validateSelection)
            ]
    
            guard didMutate else { return .merge(effects) }
            effects.append(.send(.applySelection))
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
                    voiceID: selectedVoiceID
                ),
                .send(.validateSelection)
            )
    
        case .validateSelection:
            state.isSelectionValid = state.hasValidSelection
    
            guard let instanceId = state.instanceId else { return .none }
    
            return .send(
                .response(
                    .validationUpdated(
                        .init(
                            instanceId: instanceId,
                            isValid: Self.validate(
                                language: state.selectedLanguage,
                                voiceID: state.selectedVoiceID
                            )
                        )
                    )
                )
            )
    
        case .applySelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedLanguage = state.selectedLanguage
            let selectedVoiceID = state.selectedVoiceID
    
            return runApplySelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                languageCode: selectedLanguage,
                voiceID: selectedVoiceID
            )
    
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
    
            case let .languagesUpdated(languages):
                guard state.instanceId == languages.instanceId else { return .none }
                state.applyLanguages(languages.codes)
                return .none
    
            case let .voicesUpdated(voices):
                guard state.instanceId == voices.instanceId else { return .none }
                state.voices = voices.items
                state.isBusy = false
                let didMutate = state.coerceSelections()
                state.isSelectionValid = state.hasValidSelection
                logger.debug(
                    "tts_voices_updated",
                    metadata: [
                        "voiceCount": .string("\(state.voices.count)"),
                        "isBusy": .string(state.isBusy.description)
                    ]
                )
                var effects: [Effect<Action>] = [.send(.validateSelection)]
                if didMutate { effects.append(.send(.applySelection)) }
                return .merge(effects)
    
            case let .languagePersisted(language):
                guard state.instanceId == language.instanceId else { return .none }
                state.selectedLanguage = language.code
                state.isSelectionValid = state.hasValidSelection
                return .none
    
            case let .voicePersisted(voice):
                guard state.instanceId == voice.instanceId else { return .none }
                state.selectedVoiceID = voice.id
                state.isSelectionValid = state.hasValidSelection
                return .none
    
            case let .validationUpdated(validation):
                guard state.instanceId == validation.instanceId else { return .none }
                state.isSelectionValid = validation.isValid
                return .none
            }
        }
    }
}
