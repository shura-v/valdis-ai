//
//  SelectionBootstrapper.swift
//  Valdis
//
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
        // Only Setup chooses an LLM. An empty selection also survives deletion and restart.
        await ensureLLMProviders()
        await ensureSTTProviders()
        await ensureTTSProviders()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMProviders() async {
        let existing = await storage.providerInstances.list(capability: .llm)
        if !existing.contains(where: { $0.kind == .serverBacked }) {
            await storage.providerInstances.create(capability: .llm, providerKind: .serverBacked)
        }
        let appleProviders = existing.filter { $0.kind == .apple }
        if appleProviders.isEmpty {
            let id = await storage.providerInstances.create(capability: .llm, providerKind: .apple, label: "Apple Foundation")
            await ensureAppleLlmDefaults(for: id)
        } else {
            for provider in appleProviders {
                await ensureAppleLlmDefaults(for: provider.id)
            }
        }
    }

    private func ensureSTTProviders() async {
        let existing = await storage.providerInstances.list(capability: .stt)
        let hasWhisper = existing.contains(where: { $0.kind == .whisper })
        guard hasWhisper == false else { return }
        _ = await storage.providerInstances.create(
            capability: .stt,
            providerKind: .whisper
        )
    }

    private func ensureTTSProviders() async {
        let existing = await storage.providerInstances.list(capability: .tts)
        let hasApple = existing.contains(where: { $0.kind == .apple })
        let hasTtsKit = existing.contains(where: { $0.kind == .ttsKit })

        if hasApple == false {
            _ = await storage.providerInstances.create(
                capability: .tts,
                providerKind: .apple
            )
        }

        if hasTtsKit == false {
            _ = await storage.providerInstances.create(
                capability: .tts,
                providerKind: .ttsKit
            )
        }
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

        let sttId: UUID
        if let existingId = await providerInstanceId(capability: .stt, kind: .whisper) {
            sttId = existingId
        } else {
            sttId = await storage.providerInstances.create(
                capability: .stt,
                providerKind: .whisper
            )
        }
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

        let preferredKind: ProviderKind = .apple

        guard let ttsId = await providerInstanceId(capability: .tts, kind: preferredKind) else { return }
        await storage.applySelection(
            capability: .tts,
            providerKind: preferredKind,
            instanceId: ttsId
        )
    }

    private func providerInstanceId(capability: Capability, kind: ProviderKind) async -> UUID? {
        let instances = await storage.providerInstances.list(capability: capability, providerKind: kind)
        return instances.first?.id
    }

    private func ensureAppleLlmDefaults(for instanceId: UUID) async {
        let snapshot = await storage.lastResource.snapshot(instanceId: instanceId)
        var params = snapshot?.decodeParams(LLMParams.self) ?? LLMParams()
        guard params.maxPromptTokens == nil || params.maxOutputTokens == nil else { return }
        params.maxPromptTokens = params.maxPromptTokens ?? ProviderDefaults.LLM.Apple.maxPromptTokens
        params.maxOutputTokens = params.maxOutputTokens ?? LLMParams.defaultMaxOutputTokens
        await storage.lastResource.upsert(
            instanceId: instanceId,
            resourceID: snapshot?.resourceID ?? "",
            params: params
        )
    }
}
