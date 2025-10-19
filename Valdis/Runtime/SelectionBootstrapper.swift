//
//  SelectionBootstrapper.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation
import Logging

actor SelectionBootstrapper {
    private let deps: AppDependencies
    private let log = Logger(label: "SelectionBootstrapper")

    init(deps: AppDependencies) {
        self.deps = deps
    }

    func bootstrapSelectionsIfNeeded() async {
        log.debug("Bootstrapping selections if needed")
        await ensureLLMSelection()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .llm)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let connection: ConnectionType
        var baseURL: String = ""
        let providerKind: ProviderKind
        #if os(macOS)
            connection = .remote
            baseURL = ProviderDefaults.LLM.Ollama.localBaseURL
            providerKind = .ollama
        #else
            connection = .mac
            providerKind = .serverBacked
        #endif

        let llmId = await deps.providerInstances.create(
            capability: .llm,
            providerKind: providerKind,
            connection: connection,
            baseURL: baseURL
        )
        await deps.applySelection(
            capability: .llm,
            providerKind: providerKind,
            instanceId: llmId
        )
    }

    private func ensureSTTSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .stt)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let sttId = await deps.providerInstances.create(
            capability: .stt,
            providerKind: .whisper,
            connection: .local
        )
        await deps.applySelection(
            capability: .stt,
            providerKind: .whisper,
            instanceId: sttId
        )
    }

    private func ensureTTSSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .tts)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let ttsId = await deps.providerInstances.create(
            capability: .tts,
            providerKind: .apple,
            connection: .local
        )
        await deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: ttsId
        )
    }
}
