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
            selectedVoiceID = snapshot?.params?.voiceID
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

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage
    @Dependency(\.appleTTSVoices) var appleTTSVoices

    enum CancelID: Hashable {
        case ttsVoices(UUID)
    }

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
                runListVoices(
                    instanceId: instanceId,
                    provider: provider,
                    forceRefresh: false
                ),
                .send(.validateSelection)
            )

        case .refreshLanguages:
            return .send(.refreshVoices(forceRefresh: false))

        case .refreshVoices(let forceRefresh):
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            state.error = nil
            state.isBusy = true
            return runListVoices(
                instanceId: instanceId,
                provider: provider,
                forceRefresh: forceRefresh
            )

        case .selectLanguage(let language):
            state.selectedLanguage = language?.nonEmpty
            let didMutate = state.coerceSelections()
            state.isSelectionValid = state.hasValidSelection

            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            let selectedLanguage = state.selectedLanguage

            let selectionEffects: Effect<Action> = .merge(
                runSelectLanguage(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    languageCode: selectedLanguage
                ),
                .send(.validateSelection)
            )

            guard didMutate else { return selectionEffects }
            return .concatenate(selectionEffects, .send(.applySelection))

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
            let selectedLanguage = state.selectedLanguage
            let selectedVoiceID = state.selectedVoiceID

            return .send(
                .runtimeEvent(
                    .ttsSelectionValidated(
                        instanceId: instanceId,
                        isValid: Self.validate(language: selectedLanguage, voiceID: selectedVoiceID)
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

            case .ttsVoiceSelected(let instanceId, let voiceID):
                guard instanceId == state.instanceId else { return .none }
                state.selectedVoiceID = voiceID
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

extension TTSSelectionFeature {
    private func runListVoices(
        instanceId: UUID,
        provider: ProviderDescriptor,
        forceRefresh: Bool
    ) -> Effect<Action> {
        .run { send in
            await send(.runtimeEvent(.progress(instanceId: instanceId, isActive: true)))
            do {
                if forceRefresh, provider.kind == .apple {
                    await appleTTSVoices.invalidateVoiceCache()
                }

                var descriptor = provider
                descriptor.credentials = nil

                let session = try await workflowSessions.resolveTTS(
                    WorkflowTTSSessionRequest(descriptor: descriptor)
                )
                let voices = try await session.listVoices()
                let languages = Self.extractLanguages(from: voices)

                await send(
                    .runtimeEvent(
                        .ttsLanguagesListed(
                            instanceId: instanceId,
                            languages: languages
                        )
                    )
                )
                await send(
                    .runtimeEvent(
                        .ttsVoicesListed(
                            instanceId: instanceId,
                            voices: voices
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
        .cancellable(id: CancelID.ttsVoices(instanceId), cancelInFlight: true)
    }

    private func runSelectLanguage(
        instanceId: UUID,
        providerKind: ProviderKind,
        languageCode: String?
    ) -> Effect<Action> {
        .run { send in
            await workflowStorage.selections.apply(
                WorkflowSelectionWrite(
                    capability: .tts,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: languageCode,
                    params: .none,
                    clearParams: true
                )
            )

            await send(
                .runtimeEvent(
                    .ttsLanguageSelected(
                        instanceId: instanceId,
                        languageCode: languageCode
                    )
                )
            )
        }
    }

    private func runSelectVoice(
        instanceId: UUID,
        providerKind: ProviderKind,
        voiceID: String?
    ) -> Effect<Action> {
        .run { send in
            let write = WorkflowSelectionWrite(
                capability: .tts,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: nil,
                params: voiceID.map { WorkflowSelectionParams.ttsVoice(TTSParams(voiceID: $0)) } ?? .none,
                clearParams: voiceID == nil
            )

            await workflowStorage.selections.apply(write)

            await send(
                .runtimeEvent(
                    .ttsVoiceSelected(
                        instanceId: instanceId,
                        voiceID: voiceID
                    )
                )
            )
        }
    }

    private func runApplySelection(
        instanceId: UUID,
        providerKind: ProviderKind,
        languageCode: String?,
        voiceID: String?
    ) -> Effect<Action> {
        .run { send in
            await workflowStorage.selections.apply(
                WorkflowSelectionWrite(
                    capability: .tts,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: languageCode,
                    params: .ttsVoice(TTSParams(voiceID: voiceID)),
                    clearParams: false
                )
            )

            await send(
                .runtimeEvent(
                    .ttsLanguageSelected(
                        instanceId: instanceId,
                        languageCode: languageCode
                    )
                )
            )
            await send(
                .runtimeEvent(
                    .ttsVoiceSelected(
                        instanceId: instanceId,
                        voiceID: voiceID
                    )
                )
            )
        }
    }

    private static func validate(language: String?, voiceID: String?) -> Bool {
        guard let language, language.isEmpty == false else { return false }
        guard let voiceID, voiceID.isEmpty == false else { return false }
        return true
    }

    private static func extractLanguages(from voices: [TTSVoice]) -> [String] {
        var baseCodes: Set<String> = []
        for voice in voices {
            baseCodes.insert(State.baseLanguageCode(voice.language))
        }
        return baseCodes.sorted()
    }
}
