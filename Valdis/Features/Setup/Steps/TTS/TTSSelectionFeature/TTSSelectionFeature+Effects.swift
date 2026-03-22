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
            logger.info(
                "tts_voice_refresh_inflight",
                metadata: ["instanceId": .string(instanceId.uuidString)]
            )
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

        if voices == state.voices {
            return nil
        }

        return .run { [logger] send in
            logger.info(
                "tts_voice_refresh_replayed",
                metadata: ["instanceId": .string(instanceId.uuidString), "voiceCount": .string("\(voices.count)")]
            )
            await send(
                .response(
                    .voicesUpdated(
                        .init(instanceId: instanceId, items: voices)
                    )
                )
            )
        }
    }

    func runSelectVoice(
        instanceId: UUID,
        providerKind: ProviderKind,
        voiceID: String?,
        modelID: String?
    ) -> Effect<Action> {
        .run { [logger, storageClient] send in
            let resolvedResourceID = providerKind == .ttsKit ? modelID : voiceID
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(resolvedResourceID ?? "nil"),
                    "scope": .string("voice")
                ]
            )
            let write = StorageSelectionWrite(
                capability: .tts,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: resolvedResourceID,
                params: .ttsVoice(TTSParams(voiceID: voiceID)),
                clearParams: false
            )

            await storageClient.selections.apply(write)
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(resolvedResourceID ?? "nil"),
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
        voiceID: String?,
        modelID: String?
    ) -> Effect<Action> {
        .run { [logger, storageClient] send in
            let resolvedResourceID = providerKind == .ttsKit ? modelID : voiceID
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(resolvedResourceID ?? "nil"),
                    "voiceId": .string(voiceID ?? "nil"),
                    "scope": .string("voice")
                ]
            )
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .tts,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: resolvedResourceID,
                    params: .ttsVoice(TTSParams(voiceID: voiceID)),
                    clearParams: false
                )
            )
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("tts"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(resolvedResourceID ?? "nil"),
                    "voiceId": .string(voiceID ?? "nil"),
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

    static func validate(voiceID: String?) -> Bool {
        guard let voiceID, voiceID.isEmpty == false else { return false }
        return true
    }
}
