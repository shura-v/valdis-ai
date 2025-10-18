//
//  WorkflowRuntime.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

actor WorkflowRuntime {
    private let deps: AppDependencies

    init(deps: AppDependencies) {
        self.deps = deps
    }

    func run(_ intent: AppIntent) async -> AsyncStream<RuntimeEvent> {
        let graph = map(intent: intent)
        return await handle(graphIntent: graph)
    }

    private func map(intent: AppIntent) -> GraphIntent {
        switch intent {
        case let .tts(tts):
            return .tts(map(ttsIntent: tts))
        }
    }

    private func map(ttsIntent: TTSAppIntent) -> TTSGraphIntent {
        switch ttsIntent {
        case let .listVoices(payload):
            return .listVoices(payload)
        case let .selectLanguage(payload):
            return .selectLanguage(payload)
        case let .selectVoice(payload):
            return .selectVoice(payload)
        case let .applySelection(payload):
            return .applySelection(payload)
        case let .validateSelection(payload):
            return .validateSelection(payload)
        }
    }

    private func handle(graphIntent: GraphIntent) async -> AsyncStream<RuntimeEvent> {
        switch graphIntent {
        case let .tts(ttsIntent):
            return await handle(ttsIntent: ttsIntent)
        }
    }

    private func handle(ttsIntent: TTSGraphIntent) async -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task { [deps] in
                switch ttsIntent {
                case let .listVoices(payload):
                    await handleListVoices(payload, continuation: continuation)
                case let .selectLanguage(payload):
                    await handleSelectLanguage(payload, continuation: continuation)
                case let .selectVoice(payload):
                    await handleSelectVoice(payload, continuation: continuation)
                case let .applySelection(payload):
                    await handleApplySelection(payload, continuation: continuation)
                case let .validateSelection(payload):
                    handleValidateSelection(payload, continuation: continuation)
                }
                continuation.finish()
            }
        }
    }

    private func handleListVoices(
        _ payload: TTSListVoicesIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            if payload.forceRefresh, payload.provider.kind == .apple {
                await AppleTTSProvider.invalidateVoiceCache()
            }
            let provider = deps.makeTTSProvider(
                kind: payload.provider.kind,
                baseURL: payload.provider.baseURL,
                keychainRef: payload.provider.keychainRef
            )
            let voices = try await provider.listVoices()
            let languages = Self.extractLanguages(from: voices)
            continuation.yield(.ttsLanguagesListed(instanceId: payload.instanceId, languages: languages))
            continuation.yield(.ttsVoicesListed(instanceId: payload.instanceId, voices: voices))
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleSelectLanguage(
        _ payload: TTSSelectLanguageIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .tts,
            instanceId: payload.instanceId,
            resourceID: payload.languageCode,
            params: Optional<TTSParams>.none,
            clearParams: true
        )
        continuation.yield(
            .ttsLanguageSelected(
                instanceId: payload.instanceId,
                languageCode: payload.languageCode
            )
        )
    }

    private func handleSelectVoice(
        _ payload: TTSSelectVoiceIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        if payload.voiceId == nil {
            await persistSelection(
                capability: .tts,
                instanceId: payload.instanceId,
                resourceID: nil,
                params: Optional<TTSParams>.none,
                clearParams: true
            )
        } else {
            await persistSelection(
                capability: .tts,
                instanceId: payload.instanceId,
                resourceID: nil,
                params: TTSParams(voiceId: payload.voiceId),
                clearParams: false
            )
        }
        continuation.yield(
            .ttsVoiceSelected(
                instanceId: payload.instanceId,
                voiceId: payload.voiceId
            )
        )
    }

    private func handleApplySelection(
        _ payload: TTSApplySelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .tts,
            instanceId: payload.instanceId,
            resourceID: payload.languageCode,
            params: TTSParams(voiceId: payload.voiceId),
            clearParams: false
        )
        continuation.yield(
            .ttsLanguageSelected(
                instanceId: payload.instanceId,
                languageCode: payload.languageCode
            )
        )
        continuation.yield(
            .ttsVoiceSelected(
                instanceId: payload.instanceId,
                voiceId: payload.voiceId
            )
        )
    }

    private func persistSelection(
        capability: Capability,
        instanceId: UUID,
        resourceID: String?,
        params: (any Encodable)?,
        clearParams: Bool
    ) async {
        await deps.roleSelection.apply(
            capability: capability,
            instanceId: instanceId,
            resourceID: resourceID,
            params: params,
            clearParams: clearParams
        )

        if let providerKind = await deps.providerInstances.getKind(id: instanceId) {
            await deps.lastInstance.upsert(
                capability: capability,
                providerKind: providerKind,
                lastInstanceId: instanceId
            )
        }

        if let resourceID {
            await deps.lastResource.upsert(
                instanceId: instanceId,
                resourceID: resourceID,
                params: params,
                clearParams: clearParams
            )
        }
    }

    private func handleValidateSelection(
        _ payload: TTSValidateSelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) {
        let isValid = Self.validate(language: payload.languageCode, voiceId: payload.voiceId)
        continuation.yield(.ttsSelectionValidated(instanceId: payload.instanceId, isValid: isValid))
    }

    private static func extractLanguages(from voices: [TTSVoice]) -> [String] {
        var baseCodes: Set<String> = []
        for voice in voices {
            baseCodes.insert(baseLanguageCode(voice.language))
        }
        return baseCodes.sorted()
    }

    private static func baseLanguageCode(_ code: String) -> String {
        let lower = code.lowercased()
        if let dash = lower.firstIndex(of: "-") {
            return String(lower[..<dash])
        }
        return lower
    }

    private static func validate(language: String?, voiceId: String?) -> Bool {
        guard let language, !language.isEmpty else { return false }
        guard let voiceId, !voiceId.isEmpty else { return false }
        return true
    }
}
