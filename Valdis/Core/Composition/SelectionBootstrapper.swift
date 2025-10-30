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
    private let platform: Platform
    private let log = Logger(label: "SelectionBootstrapper")

    init(storage: Storage, platform: Platform = .current) {
        self.storage = storage
        self.platform = platform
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

        let storageKind: StorageKind
        var baseURL: String = ""
        let providerKind: ProviderKind
        #if os(macOS)
            storageKind = .providerLocal
            baseURL = ProviderDefaults.LLM.Ollama.localBaseURL
            providerKind = .ollama
        #else
            storageKind = .remote
            providerKind = .serverBacked
        #endif

        let connectionType: ConnectionType
        #if os(macOS)
            connectionType = .http
        #else
            connectionType = .serverBacked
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
            storageKind: storageKind,
            connectionType: connectionType,
            baseURL: baseURL,
            authKind: authKind
        )
        await storage.applySelection(
            capability: .llm,
            providerKind: providerKind,
            instanceId: llmId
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
            providerKind: .whisper,
            storageKind: .appSupport,
            connectionType: .onDevice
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
            providerKind: .apple,
            storageKind: .system,
            connectionType: .onDevice
        )
        await storage.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: ttsId
        )
    }

}

extension SelectionBootstrapper {
    enum Platform: Sendable {
        case macOS
        case iOS
    }
}

private extension SelectionBootstrapper.Platform {
    static var current: Self {
        #if os(macOS)
            return .macOS
        #else
            return .iOS
        #endif
    }
}

