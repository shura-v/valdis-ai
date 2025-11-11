//
//  TTSSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct TTSSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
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
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case refreshLanguages
        case refreshVoices(forceRefresh: Bool)
        case selectLanguage(String?)
        case selectVoice(String?)
        case validateSelection
        case applySelection
        case response(Response)
    }

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.TTSSelectionFeature")

    enum CancelID: Hashable {
        case ttsVoices(UUID)
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .none

        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            let voices = sessionState.inventory.compactMap(\.voice)
            let inventoryEffect: Effect<Action>
            if
                sessionState.phase == .connected,
                let instanceId = state.instanceId,
                let providerId = state.provider?.id,
                sessionState.provider?.id == providerId,
                voices.isEmpty == false,
                voices != state.voices
            {
                let languages = Self.extractLanguages(from: voices)
                inventoryEffect = .concatenate(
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
            } else {
                inventoryEffect = .none
            }

            let fetchEffect: Effect<Action> =
                voices.isEmpty
                ? synchronizeVoicesIfReady(state: &state, forceRefresh: nil)
                : .none

            return .merge(inventoryEffect, fetchEffect)

        case let .capabilityEntryUpdated(entry):
            let previousInstanceId = state.instanceId
            let selection = entry.selection
            let nextInstanceId = selection?.instanceId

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
                state.selectedLanguage = nil
                state.selectedVoiceID = nil
            }
            state.error = nil
            if previousInstanceId != nextInstanceId {
                state.voices = []
                state.languages = []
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

            var effects: [Effect<Action>] = [
                .send(.validateSelection),
                synchronizeVoicesIfReady(state: &state, forceRefresh: nil)
            ]

            if let previousInstanceId, previousInstanceId != nextInstanceId {
                effects.append(.cancel(id: CancelID.ttsVoices(previousInstanceId)))
            }

            return .merge(effects)

        case .refreshLanguages:
            return .send(.refreshVoices(forceRefresh: false))

        case .refreshVoices(let forceRefresh):
            state.error = nil
            return synchronizeVoicesIfReady(
                state: &state,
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
                guard state.instanceId == progress.instanceId else { return .none }
                state.isBusy = progress.isActive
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
                let didMutate = state.coerceSelections()
                state.isSelectionValid = state.hasValidSelection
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

extension TTSSelectionFeature {
    private func synchronizeVoicesIfReady(
        state: inout State,
        forceRefresh: Bool?
    ) -> Effect<Action> {
        guard
            let instanceId = state.instanceId,
            let entryProviderId = state.provider?.id,
            let sessionState = state.sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.id == entryProviderId
        else {
            return .none
        }

        state.isBusy = true
        return runListVoices(
            instanceId: instanceId,
            forceRefresh: forceRefresh ?? false
        )
    }

    private func runListVoices(
        instanceId: UUID,
        forceRefresh: Bool
    ) -> Effect<Action> {
        .run { [instanceId] send in
            await send(.response(.progress(.init(instanceId: instanceId, isActive: true))))
            do {
                let inventory = try await setupSessions.runListVoices(
                    forceRefresh
                )
                let voices = inventory.compactMap(\.voice)
                let languages = Self.extractLanguages(from: voices)

                await send(
                    .response(
                        .languagesUpdated(
                            .init(instanceId: instanceId, codes: languages)
                        )
                    )
                )
                await send(
                    .response(
                        .voicesUpdated(
                            .init(instanceId: instanceId, items: voices)
                        )
                    )
                )
                await send(.response(.progress(.init(instanceId: instanceId, isActive: false))))
            } catch is CancellationError {
                await send(.response(.progress(.init(instanceId: instanceId, isActive: false))))
            } catch {
                await send(
                    .response(
                        .failed(
                            .init(
                                instanceId: instanceId,
                                message: error.localizedDescription
                            )
                        )
                    )
                )
                await send(.response(.progress(.init(instanceId: instanceId, isActive: false))))
            }
        }
        .cancellable(id: CancelID.ttsVoices(instanceId), cancelInFlight: true)
    }

    private func runSelectLanguage(
        instanceId: UUID,
        providerKind: ProviderKind,
        languageCode: String?
    ) -> Effect<Action> {
        .run { [storageClient] send in
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .tts,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: languageCode,
                    params: .none,
                    clearParams: true
                )
            )

            await send(
                .response(
                    .languagePersisted(
                        .init(instanceId: instanceId, code: languageCode)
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
        .run { [logger, storageClient] send in
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(voiceID ?? "nil"),
                    "scope": .string("voice")
                ]
            )
            let write = StorageSelectionWrite(
                capability: .tts,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: nil,
                params: voiceID.map { StorageSelectionParams.ttsVoice(TTSParams(voiceID: $0)) } ?? .none,
                clearParams: voiceID == nil
            )

            await storageClient.selections.apply(write)
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(voiceID ?? "nil"),
                    "scope": .string("voice")
                ]
            )

            await send(
                .response(
                    .voicePersisted(
                        .init(instanceId: instanceId, id: voiceID)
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
        .run { [logger, storageClient] send in
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(languageCode ?? "nil"),
                    "voiceId": .string(voiceID ?? "nil"),
                    "scope": .string("language")
                ]
            )
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .tts,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: languageCode,
                    params: .ttsVoice(TTSParams(voiceID: voiceID)),
                    clearParams: false
                )
            )
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(languageCode ?? "nil"),
                    "voiceId": .string(voiceID ?? "nil"),
                    "scope": .string("language")
                ]
            )

            await send(
                .response(
                    .languagePersisted(
                        .init(instanceId: instanceId, code: languageCode)
                    )
                )
            )
            await send(
                .response(
                    .voicePersisted(
                        .init(instanceId: instanceId, id: voiceID)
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

extension TTSSelectionFeature.Action {
    enum Response: Equatable {
        case progress(Progress)
        case failed(Failure)
        case languagesUpdated(LanguagesUpdated)
        case voicesUpdated(VoicesUpdated)
        case languagePersisted(LanguagePersisted)
        case voicePersisted(VoicePersisted)
        case validationUpdated(ValidationUpdated)
    }

    struct Progress: Equatable {
        var instanceId: UUID
        var isActive: Bool
    }

    struct Failure: Equatable {
        var instanceId: UUID
        var message: String
    }

    struct LanguagesUpdated: Equatable {
        var instanceId: UUID
        var codes: [String]
    }

    struct VoicesUpdated: Equatable {
        var instanceId: UUID
        var items: [TTSVoice]
    }

    struct LanguagePersisted: Equatable {
        var instanceId: UUID
        var code: String?
    }

    struct VoicePersisted: Equatable {
        var instanceId: UUID
        var id: String?
    }

    struct ValidationUpdated: Equatable {
        var instanceId: UUID
        var isValid: Bool
    }
}
