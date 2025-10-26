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
        await ensureHistorySelection()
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

    private func ensureHistorySelection() async {
        guard let llmSelection = await storage.roleSelection.snapshot(capability: .llm) else {
            log.warning("Skipping history bootstrap: missing LLM selection")
            return
        }

        guard let llmProvider = await storage.providerInstances.snapshot(id: llmSelection.instanceId) else {
            log.warning(
                "Skipping history bootstrap: missing LLM provider",
                metadata: ["instanceId": .stringConvertible(llmSelection.instanceId)]
            )
            return
        }

        let desiredMode = desiredHistoryMode(for: llmProvider)
        let existingRecord = await storage.roleSelection.snapshot(capability: .history)
        let existingMode = existingRecord.flatMap { record in
            HistorySelectionParams.from(data: record.paramsJSON)?.mode
        }

        guard existingMode != desiredMode else {
            log.debug("History selection already matches desired mode", metadata: ["mode": .string(desiredMode.rawValue)])
            return
        }

        log.debug(
            "Applying history selection",
            metadata: [
                "mode": .string(desiredMode.rawValue),
                "baseURL": .string(llmProvider.baseURL)
            ]
        )

        await storage.roleSelection.apply(
            capability: .history,
            instanceId: UUIDGenerator.null,
            resourceID: desiredMode.rawValue,
            params: HistorySelectionParams(mode: desiredMode),
            clearParams: false
        )
    }

    private func desiredHistoryMode(for provider: ProviderInstanceSnapshot) -> HistorySelectionMode {
        switch platform {
        case .macOS:
            return .local
        case .iOS:
            guard provider.providerKind == .serverBacked,
                  provider.connectionType == .serverBacked,
                  isLoopback(baseURL: provider.baseURL) == false else {
                return .local
            }
            return .serverBacked
        }
    }

    private func isLoopback(baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return false }

        if let components = URLComponents(string: trimmed), let host = components.host?.lowercased() {
            return Self.loopbackHosts.contains(host)
        }

        let lowercased = trimmed.lowercased()
        return Self.loopbackHosts.contains(lowercased)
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

private extension SelectionBootstrapper {
    static let loopbackHosts: Set<String> = [
        "localhost",
        "127.0.0.1",
        "::1"
    ]
}
