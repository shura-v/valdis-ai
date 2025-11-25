import ComposableArchitecture
import Foundation
import Logging

extension TTSSelectionFeature {
    func requestVoiceRefresh(instanceId: UUID) -> Effect<Action> {
        let logger = self.logger
        return .run { [instanceId, capabilitySessions, logger] send in
            logger.info(
                "tts_voice_refresh_requested",
                metadata: ["instanceId": .string(instanceId.uuidString)]
            )
            await send(.response(.progress(.init(instanceId: instanceId, isActive: true))))
            await capabilitySessions.refreshInventory(.tts)
            await send(.response(.progress(.init(instanceId: instanceId, isActive: false))))
        }
        .cancellable(id: CancelID.ttsVoices(instanceId), cancelInFlight: true)
    }

    func replayVoicesIfAvailable(state: inout State) -> Effect<Action>? {
        guard
            let sessionState = state.sessionState,
            let sessionProviderId = sessionState.provider?.id,
            let entryProviderId = state.provider?.id,
            sessionProviderId == entryProviderId,
            let instanceId = state.instanceId
        else {
            return nil
        }

        let voices = sessionState.inventory.compactMap(\.voice)
        guard voices.isEmpty == false else { return nil }

        let languages = Self.extractLanguages(from: voices)
        if voices == state.voices {
            return nil
        }

        return .concatenate(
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
    }

    func runSelectLanguage(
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
                    params: .ttsVoice(TTSParams(voiceID: nil)),
                    clearParams: false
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

    func runSelectVoice(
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
                params: .ttsVoice(TTSParams(voiceID: voiceID)),
                clearParams: false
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

    func runApplySelection(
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

    static func validate(language: String?, voiceID: String?) -> Bool {
        guard let language, language.isEmpty == false else { return false }
        guard let voiceID, voiceID.isEmpty == false else { return false }
        return true
    }

    static func extractLanguages(from voices: [TTSVoice]) -> [String] {
        var baseCodes: Set<String> = []
        for voice in voices {
            baseCodes.insert(State.baseLanguageCode(voice.language))
        }
        return baseCodes.sorted()
    }
}
