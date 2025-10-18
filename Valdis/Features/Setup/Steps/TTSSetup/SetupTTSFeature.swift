//
//  SetupTTSFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import ComposableArchitecture
import Foundation

struct SetupTTSFeature: Reducer {
    struct State: Equatable {
        var voices: [TTSVoice] = []
        var isBusy: Bool = false
        var error: String? = nil
        var providerId: UUID? = nil
        var hasLoadedVoices: Bool = false
        var hasAppeared: Bool = false
        var isSelectionValid: Bool = false
    }

    enum Action: Equatable {
        case onAppear
        case refreshTapped
        case selectLanguage(String?)
        case selectVoice(String?)
        case selectionUpdated(providerId: UUID?)
        case validateSelection
        case runtimeEvent(RuntimeEvent)
    }

    @Dependency(\.workflowRuntime) var workflowRuntime

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .onAppear:
            state.hasAppeared = true
            if state.providerId != nil, !state.hasLoadedVoices, !state.isBusy {
                return loadVoices(state: &state, forceRefresh: false)
            }
            return .none

        case let .selectionUpdated(providerId):
            let providerChanged = state.providerId != providerId && providerId != nil
            state.providerId = providerId
            if providerChanged {
                state.hasLoadedVoices = false
                state.isSelectionValid = false
            }
            if providerId == nil {
                state.isSelectionValid = false
            }
            if state.hasAppeared,
               state.providerId != nil,
               (!state.hasLoadedVoices || providerChanged),
               !state.isBusy {
                return loadVoices(state: &state, forceRefresh: false)
            }
            return .none

        case .validateSelection:
            let providerId = state.providerId
            return .run { send in
                for await event in workflowRuntime.run(.ttsValidateSelection(providerId: providerId)) {
                    await send(.runtimeEvent(event))
                }
            }

        case .refreshTapped:
            return loadVoices(state: &state, forceRefresh: true)

        case let .selectLanguage(language):
            guard let providerId = state.providerId else { return .none }
            return .run { send in
                for await event in workflowRuntime.run(
                    .ttsSelectLanguage(providerId: providerId, language: language)
                ) {
                    await send(.runtimeEvent(event))
                }
            }

        case let .selectVoice(voiceId):
            guard let providerId = state.providerId else { return .none }
            return .run { send in
                for await event in workflowRuntime.run(
                    .ttsSelectVoice(providerId: providerId, voiceId: voiceId)
                ) {
                    await send(.runtimeEvent(event))
                }
            }

        case let .runtimeEvent(event):
            switch event {
            case let .ttsVoicesListed(_, voices):
                state.voices = voices
                state.hasLoadedVoices = true
                state.isBusy = false
                state.error = nil
            case let .error(runtimeError):
                state.error = runtimeError.message
                state.isBusy = false
            case .completed:
                state.isBusy = false
            case let .ttsSelectionValidated(isValid):
                state.isSelectionValid = isValid
            default:
                break
            }
            return .none
        }
    }

    private func loadVoices(state: inout State, forceRefresh: Bool) -> Effect<Action> {
        guard let providerId = state.providerId else { return .none }
        state.isBusy = true
        state.error = nil
        return .run { send in
            for await event in workflowRuntime.run(
                .ttsListVoices(providerId: providerId, forceRefresh: forceRefresh)
            ) {
                await send(.runtimeEvent(event))
            }
        }
    }
}

extension SetupTTSFeature.State {
    var availableLanguages: [String] {
        let bases = Set(voices.map { baseLanguageCode($0.language) })
        return Array(bases).sorted { localizedName(for: $0) < localizedName(for: $1) }
    }

    func voices(for language: String?) -> [TTSVoice] {
        guard let language, !language.isEmpty else {
            return voices.sorted { $0.name < $1.name }
        }
        return voices
            .filter { baseLanguageCode($0.language) == language }
            .sorted { $0.name < $1.name }
    }
}

private func baseLanguageCode(_ code: String) -> String {
    let lower = code.lowercased()
    if let dash = lower.firstIndex(of: "-") {
        return String(lower[..<dash])
    }
    return lower
}

private func localizedName(for languageCode: String) -> String {
    Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
}
