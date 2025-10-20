//
//  TTSSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture
import Foundation

@Reducer
struct TTSSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderDescriptor?
        var voices: [TTSVoice] = []
        var languages: [String] = []
        var selectedLanguage: String?
        var selectedVoiceID: String?
        var isBusy: Bool = false
        var error: String?
        var isSelectionValid: Bool = false

        var voicesForSelectedLanguage: [TTSVoice] {
            guard let language = selectedLanguage else { return [] }
            return
                voices
                .filter { State.baseLanguageCode($0.language) == language }
                .sorted { $0.name < $1.name }
        }

        var hasValidSelection: Bool {
            guard let selectedLanguage, !selectedLanguage.isEmpty else { return false }
            guard let selectedVoiceID, !selectedVoiceID.isEmpty else { return false }
            return true
        }

        var localizedLanguages: [String] {
            languages
                .sorted { localizedName(for: $0) < localizedName(for: $1) }
        }

        func languageLabel(for languageCode: String) -> String {
            localizedName(for: languageCode)
        }

        mutating func updateSelection(from snapshot: RoleSelectionSnapshot<TTSParams>?) {
            selectedLanguage = snapshot?.resourceID
            selectedVoiceID = snapshot?.params?.voiceId
        }

        mutating func applyLanguages(_ languages: [String]) {
            self.languages = languages
        }

        @discardableResult
        mutating func coerceSelections() -> Bool {
            var didMutate = false
            let sortedLanguages = localizedLanguages
            if sortedLanguages.isEmpty {
                if selectedLanguage != nil || selectedVoiceID != nil {
                    selectedLanguage = nil
                    selectedVoiceID = nil
                    didMutate = true
                }
                return didMutate
            }

            if let selectedLanguage, sortedLanguages.contains(selectedLanguage) == false {
                self.selectedLanguage = sortedLanguages.first
                didMutate = true
            } else if selectedLanguage == nil {
                selectedLanguage = sortedLanguages.first
                didMutate = true
            }

            guard let currentLanguage = selectedLanguage else {
                if selectedVoiceID != nil {
                    selectedVoiceID = nil
                    didMutate = true
                }
                return didMutate
            }

            let voicesForLanguage =
                voices
                .filter { State.baseLanguageCode($0.language) == currentLanguage }
                .sorted { $0.name < $1.name }

            if let selectedVoiceID,
                voicesForLanguage.contains(where: { $0.id == selectedVoiceID }) == false
            {
                self.selectedVoiceID = voicesForLanguage.first?.id
                didMutate = true
            } else if selectedVoiceID == nil {
                selectedVoiceID = voicesForLanguage.first?.id
                didMutate = true
            }

            return didMutate
        }

        static func baseLanguageCode(_ code: String) -> String {
            let lower = code.lowercased()
            if let dash = lower.firstIndex(of: "-") { return String(lower[..<dash]) }
            return lower
        }

        private func localizedName(for languageCode: String) -> String {
            Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
        }
    }

    enum Action: Equatable {
        case loadInitial(InitialPayload)
        case refreshLanguages
        case refreshVoices(forceRefresh: Bool)
        case selectLanguage(String?)
        case selectVoice(String?)
        case validateSelection
        case applySelection
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var provider: ProviderDescriptor?
        var snapshot: RoleSelectionSnapshot<TTSParams>?
    }

    @Dependency(\.workflowRuntime) var workflowRuntime

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .loadInitial(let payload):
            let previousInstanceId = state.instanceId
            let hadVoices = state.voices.isEmpty == false

            state.provider = payload.provider
            state.instanceId = payload.instanceId
            state.updateSelection(from: payload.snapshot)
            state.error = nil

            guard let instanceId = payload.instanceId, let provider = payload.provider else {
                state.voices = []
                state.languages = []
                state.isBusy = false
                state.isSelectionValid = false
                return .none
            }

            let shouldReload = previousInstanceId != payload.instanceId || !hadVoices
            state.isSelectionValid = state.hasValidSelection

            guard shouldReload else { return .send(.validateSelection) }

            state.voices = []
            state.languages = []
            state.isBusy = true

            return .merge(
                .run { send in
                    let events = await workflowRuntime.run(
                        .tts(
                            .listVoices(
                                .init(
                                    instanceId: instanceId,
                                    provider: provider,
                                    forceRefresh: false
                                )
                            )
                        )
                    )
                    for await event in events {
                        await send(.runtimeEvent(event))
                    }
                },
                .send(.validateSelection)
            )

        case .refreshLanguages:
            return .send(.refreshVoices(forceRefresh: false))

        case .refreshVoices(let forceRefresh):
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.error = nil
            state.isBusy = true
            return .run { send in
                let events = await workflowRuntime.run(
                    .tts(
                        .listVoices(
                            .init(
                                instanceId: instanceId,
                                provider: provider,
                                forceRefresh: forceRefresh
                            )
                        )
                    )
                )
                for await event in events {
                    await send(.runtimeEvent(event))
                }
            }

        case .selectLanguage(let language):
            state.selectedLanguage = language?.nonEmpty
            let didMutate = state.coerceSelections()
            state.isSelectionValid = state.hasValidSelection

            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedLanguage = state.selectedLanguage

            let selectionEffects: Effect<Action> = .merge(
                .run { send in
                    let events = await workflowRuntime.run(
                        .tts(
                            .selectLanguage(
                                .init(
                                    instanceId: instanceId,
                                    providerKind: provider.kind,
                                    languageCode: selectedLanguage
                                )
                            )
                        )
                    )
                    for await event in events {
                        await send(.runtimeEvent(event))
                    }
                },
                .send(.validateSelection)
            )

            guard didMutate else { return selectionEffects }
            return .concatenate(selectionEffects, .send(.applySelection))

        case .selectVoice(let voiceId):
            state.selectedVoiceID = voiceId?.nonEmpty
            state.isSelectionValid = state.hasValidSelection

            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedVoiceID = state.selectedVoiceID

            return .merge(
                .run { send in
                    let events = await workflowRuntime.run(
                        .tts(
                            .selectVoice(
                                .init(
                                    instanceId: instanceId,
                                    providerKind: provider.kind,
                                    voiceId: selectedVoiceID
                                )
                            )
                        )
                    )
                    for await event in events {
                        await send(.runtimeEvent(event))
                    }
                },
                .send(.validateSelection)
            )

        case .validateSelection:
            state.isSelectionValid = state.hasValidSelection

            guard let instanceId = state.instanceId else { return .none }
            let selectedLanguage = state.selectedLanguage
            let selectedVoiceID = state.selectedVoiceID

            return .run { send in
                let events = await workflowRuntime.run(
                    .tts(
                        .validateSelection(
                            .init(
                                instanceId: instanceId,
                                languageCode: selectedLanguage,
                                voiceId: selectedVoiceID
                            )
                        )
                    )
                )
                for await event in events {
                    await send(.runtimeEvent(event))
                }
            }

        case .applySelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedLanguage = state.selectedLanguage
            let selectedVoiceID = state.selectedVoiceID

            return .run { send in
                let events = await workflowRuntime.run(
                    .tts(
                        .applySelection(
                            .init(
                                instanceId: instanceId,
                                providerKind: provider.kind,
                                languageCode: selectedLanguage,
                                voiceId: selectedVoiceID
                            )
                        )
                    )
                )
                for await event in events {
                    await send(.runtimeEvent(event))
                }
            }

        case .runtimeEvent(let event):
            switch event {
            case .progress(let instanceId, let isActive):
                guard instanceId == state.instanceId else { return .none }
                state.isBusy = isActive
                if isActive { state.error = nil }
                return .none

            case .error(let instanceId, let message):
                guard instanceId == state.instanceId else { return .none }
                state.error = message
                state.isBusy = false
                return .none

            case .ttsLanguagesListed(let instanceId, let languages):
                guard instanceId == state.instanceId else { return .none }
                state.applyLanguages(languages)
                return .none

            case .ttsVoicesListed(let instanceId, let voices):
                guard instanceId == state.instanceId else { return .none }
                state.voices = voices
                let didMutate = state.coerceSelections()
                state.isSelectionValid = state.hasValidSelection
                var effects: [Effect<Action>] = [.send(.validateSelection)]
                if didMutate { effects.append(.send(.applySelection)) }
                return .merge(effects)

            case .ttsLanguageSelected(let instanceId, let languageCode):
                guard instanceId == state.instanceId else { return .none }
                state.selectedLanguage = languageCode
                state.isSelectionValid = state.hasValidSelection
                return .none

            case .ttsVoiceSelected(let instanceId, let voiceId):
                guard instanceId == state.instanceId else { return .none }
                state.selectedVoiceID = voiceId
                state.isSelectionValid = state.hasValidSelection
                return .none

            case .ttsSelectionValidated(let instanceId, let isValid):
                guard instanceId == state.instanceId else { return .none }
                state.isSelectionValid = isValid
                return .none
            default:
                return .none
            }
        }
    }
}
