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
    private let applySelection: @Sendable (StorageSelectionWrite) async throws -> Void
    private let log = Logger(label: "SelectionBootstrapper")

    init(
        storage: Storage,
        selectionApply: @escaping @Sendable (StorageSelectionWrite) async throws -> Void
    ) {
        self.storage = storage
        self.applySelection = selectionApply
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

        var baseURL: String = ""
        let providerKind: ProviderKind
        #if os(macOS)
            baseURL = ProviderDefaults.LLM.Ollama.localBaseURL
            providerKind = .ollama
        #else
            providerKind = .serverBacked
        #endif


        let authKind: AuthKind?
        #if os(macOS)
            authKind = providerKind == .ollama ? .bearer : nil
        #else
            authKind = nil
        #endif

        let llmId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: providerKind,
            baseURL: baseURL,
            authKind: authKind
        )
        await persistSelection(
            StorageSelectionWrite(
                capability: .llm,
                providerKind: providerKind,
                instanceId: llmId,
                resourceID: nil,
                params: .llm(LLMParams(maxContextMessages: 20)),
                clearParams: false
            )
        )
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
        await persistSelection(
            StorageSelectionWrite(
                capability: .stt,
                providerKind: .whisper,
                instanceId: sttId,
                resourceID: nil,
                params: .none,
                clearParams: false
            )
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
        await persistSelection(
            StorageSelectionWrite(
                capability: .tts,
                providerKind: .apple,
                instanceId: ttsId,
                resourceID: nil,
                params: .none,
                clearParams: false
            )
        )
    }

    private func persistSelection(_ write: StorageSelectionWrite) async {
        do {
            try await applySelection(write)
        } catch {
            log.error(
                "bootstrap_selection_apply_failed",
                metadata: [
                    "capability": .string(write.capability.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
