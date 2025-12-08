//
//  SelectionBootstrapper.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation
import Logging

actor SelectionBootstrapper {
    private let storage: Storage
    private let log = Logger(label: "SelectionBootstrapper")

    init(storage: Storage) {
        self.storage = storage
    }

    func bootstrapSelectionsIfNeeded() async {
        log.debug("Bootstrapping selections if needed")
        await ensureLLMSelection()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMSelection() async {
        let currentSelection = await storage.roleSelection.snapshot(capability: .llm)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await storage.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        #if os(macOS)
            let instanceId = await storage.providerInstances.create(
                capability: .llm,
                providerKind: .ollama,
                baseURL: ProviderDefaults.LLM.Ollama.localBaseURL,
                authKind: AuthKind.bearer
            )
            await storage.applySelection(
                capability: .llm,
                providerKind: .ollama,
                instanceId: instanceId,
                params: LLMParams(
                    contextWindowTokens: ProviderDefaults.LLM.Ollama.defaultContextWindowTokens
                )
            )
#else
            let instanceId = await storage.providerInstances.create(
                capability: .llm,
                providerKind: .serverBacked,
                baseURL: "",
                params: ProviderInstanceParams(
                    realtimePayloadLimitBytes: ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes
                )
            )
            await storage.applySelection(
                capability: .llm,
                providerKind: .serverBacked,
                instanceId: instanceId,
                params: LLMParams(
                    contextWindowTokens: ProviderDefaults.LLM.Ollama.defaultContextWindowTokens
                )
            )
#endif
    }

    private func ensureSTTSelection() async {
        let currentSelection = await storage.roleSelection.snapshot(capability: .stt)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await storage.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let sttId = await storage.providerInstances.create(
            capability: .stt,
            providerKind: .whisper
        )
        await storage.applySelection(
            capability: .stt,
            providerKind: .whisper,
            instanceId: sttId
        )
    }

    private func ensureTTSSelection() async {
        let currentSelection = await storage.roleSelection.snapshot(capability: .tts)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await storage.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let ttsId = await storage.providerInstances.create(
            capability: .tts,
            providerKind: .apple
        )
        await storage.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: ttsId
        )
    }
}
