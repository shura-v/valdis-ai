//
//  SelectionBootstrapper.swift
//  Valdis
//
//

import Foundation
import Logging
#if canImport(FoundationModels)
import FoundationModels
#endif

actor SelectionBootstrapper {
    private let storage: Storage
    private let isCloudProviderBootstrapEnabled: @Sendable () async -> Bool
    private let canPreferAppleFoundationDefaultOnMac: @Sendable () async -> Bool
    private let log = Logger(label: "SelectionBootstrapper")

    init(
        storage: Storage,
        isCloudProviderBootstrapEnabled: @escaping @Sendable () async -> Bool = {
            SelectionBootstrapper.cloudProviderBootstrapEnabledByBuildFlag()
        },
        canPreferAppleFoundationDefaultOnMac: @escaping @Sendable () async -> Bool = {
            await SelectionBootstrapper.appleFoundationDefaultAvailability()
        }
    ) {
        self.storage = storage
        self.isCloudProviderBootstrapEnabled = isCloudProviderBootstrapEnabled
        self.canPreferAppleFoundationDefaultOnMac = canPreferAppleFoundationDefaultOnMac
    }

    func bootstrapSelectionsIfNeeded() async {
        log.debug("Bootstrapping selections if needed")
        await ensureLLMProviders()
        await ensureSTTProviders()
        await ensureTTSProviders()
        await ensureLLMSelection()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMProviders() async {
        let existing = await storage.providerInstances.list(capability: .llm)
        let existingKinds = Set(existing.map(\.kind))
        let shouldSeedCloudProviders = await isCloudProviderBootstrapEnabled()
        var appleInstanceIds = existing.compactMap { snapshot in
            snapshot.kind == .apple ? snapshot.id : nil
        }
        let existingOpenAICompatible = existing.filter { $0.kind == .openAICompatible }
        let hasOpenAISeed = existingOpenAICompatible.contains { $0.params.openAICompatibleKind?.lowercased() == "openai" }
        let hasOpenAICompatibleSeed = existingOpenAICompatible.contains {
            $0.params.openAICompatibleKind?.lowercased() == "openai-compatible"
        }
        let hasOpenRouterSeed = existingOpenAICompatible.contains { $0.params.openAICompatibleKind?.lowercased() == "openrouter" }
        let hasDeepSeekSeed = existingOpenAICompatible.contains { $0.params.openAICompatibleKind?.lowercased() == "deepseek" }
        let hasGrokSeed = existingOpenAICompatible.contains { $0.params.openAICompatibleKind?.lowercased() == "grok" }
        let hasLMStudioSeed = existingOpenAICompatible.contains { $0.params.openAICompatibleKind?.lowercased() == "lmstudio" }
        let hasAnthropicSeed = existing.contains { $0.kind == .anthropic }
        #if os(macOS)
            let requiredKinds: [ProviderKind] = [.ollama, .apple, .serverBacked]
        #else
            let requiredKinds: [ProviderKind] = [.serverBacked, .apple, .ollama]
        #endif

        for kind in requiredKinds where existingKinds.contains(kind) == false {
            switch kind {
            case .ollama:
                _ = await storage.providerInstances.create(
                    capability: .llm,
                    providerKind: .ollama,
                    baseURL: ProviderDefaults.LLM.Ollama.localBaseURL,
                    authKind: AuthKind.bearer
                )
            case .serverBacked:
                _ = await storage.providerInstances.create(
                    capability: .llm,
                    providerKind: .serverBacked,
                    baseURL: ""
                )
            case .openAICompatible:
                // handled below per-kind seeds
                break
            case .anthropic:
                break
            case .apple:
                let appleId = await storage.providerInstances.create(
                    capability: .llm,
                    providerKind: .apple,
                    label: "Apple Foundation"
                )
                appleInstanceIds.append(appleId)
            case .whisper, .ttsKit:
                break
            }
        }

        #if os(macOS)
            if shouldSeedCloudProviders, hasOpenAISeed == false {
                await createOpenAISeed(storage: storage)
            }
            if shouldSeedCloudProviders, hasOpenAICompatibleSeed == false {
                await createOpenAICompatibleSeed(storage: storage)
            }
            if shouldSeedCloudProviders, hasOpenRouterSeed == false {
                await createOpenRouterSeed(storage: storage)
            }
            if shouldSeedCloudProviders, hasDeepSeekSeed == false {
                await createDeepSeekSeed(storage: storage)
            }
            if shouldSeedCloudProviders, hasGrokSeed == false {
                await createGrokSeed(storage: storage)
            }
        #endif
        if hasLMStudioSeed == false {
            await createLMStudioSeed(storage: storage)
        }
        #if os(macOS)
            if shouldSeedCloudProviders, hasAnthropicSeed == false {
                await createAnthropicSeed(storage: storage)
            }
        #endif

        for instanceId in appleInstanceIds {
            await ensureLlmDefaults(for: instanceId)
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
            let preferredKind: ProviderKind
            if await isCloudProviderBootstrapEnabled() == false,
               await canPreferAppleFoundationDefaultOnMac() {
                preferredKind = .apple
            } else {
                preferredKind = .ollama
            }
            guard let instanceId = await providerInstanceId(capability: .llm, kind: preferredKind) else { return }
            let maxPromptTokens: Int
            switch preferredKind {
            case .apple:
                maxPromptTokens = ProviderDefaults.LLM.Apple.maxPromptTokens
            case .ollama:
                maxPromptTokens = ProviderDefaults.LLM.Ollama.maxPromptTokens
            case .serverBacked, .openAICompatible, .anthropic, .whisper, .ttsKit:
                maxPromptTokens = ProviderDefaults.LLM.Ollama.maxPromptTokens
            }
            await storage.applySelection(
                capability: .llm,
                providerKind: preferredKind,
                instanceId: instanceId,
                params: LLMParams(
                    maxPromptTokens: maxPromptTokens,
                    maxOutputTokens: LLMParams.defaultMaxOutputTokens
                )
            )
        #else
            guard let instanceId = await providerInstanceId(capability: .llm, kind: .serverBacked) else { return }
            await storage.applySelection(
                capability: .llm,
                providerKind: .serverBacked,
                instanceId: instanceId,
                params: LLMParams(
                    maxPromptTokens: ProviderDefaults.LLM.Ollama.maxPromptTokens,
                    maxOutputTokens: LLMParams.defaultMaxOutputTokens
                )
            )
        #endif
    }

    private static func cloudProviderBootstrapEnabledByBuildFlag() -> Bool {
        #if ENABLE_CLOUD_BOOTSTRAP
            return true
        #else
            return false
        #endif
    }

    private static func appleFoundationDefaultAvailability() async -> Bool {
        #if os(macOS) && canImport(FoundationModels)
            if #available(macOS 26, *) {
                return SystemLanguageModel.default.availability == .available
            }
        #endif
        return false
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

    private func providerInstanceId(
        capability: Capability,
        kind: ProviderKind
    ) async -> UUID? {
        let instances = await storage.providerInstances.list(capability: capability)
        return instances.first(where: { $0.kind == kind })?.id
    }

    private func ensureLlmDefaults(for instanceId: UUID) async {
        let instance = await storage.providerInstances.snapshot(id: instanceId)
        let defaultTokens: Int
        let maxOutputTokens: Int
        switch instance?.kind {
        case .apple:
            defaultTokens = ProviderDefaults.LLM.Apple.maxPromptTokens
            maxOutputTokens = LLMParams.defaultMaxOutputTokens
        case .openAICompatible:
            defaultTokens = ProviderDefaults.LLM.safeMinimumPromptTokens
            maxOutputTokens = ProviderDefaults.LLM.OpenAICompatible.maxOutputTokens
        case .anthropic:
            defaultTokens = ProviderDefaults.LLM.safeMinimumPromptTokens
            maxOutputTokens = ProviderDefaults.LLM.Anthropic.maxOutputTokens
        default:
            defaultTokens = ProviderDefaults.LLM.Ollama.maxPromptTokens
            maxOutputTokens = ProviderDefaults.LLM.Ollama.maxOutputTokens
        }
        let snapshot = await storage.lastResource.snapshot(instanceId: instanceId)
        var params = snapshot?.decodeParams(LLMParams.self) ?? LLMParams()
        let needsPromptTokens = params.maxPromptTokens == nil
        let needsOutput = params.maxOutputTokens == nil
        guard needsPromptTokens || needsOutput else { return }
        let resourceID = snapshot?.resourceID ?? ""
        if params.maxPromptTokens == nil {
            params.maxPromptTokens = defaultTokens
        }
        if params.maxOutputTokens == nil {
            params.maxOutputTokens = params.sanitizedMaxOutputTokens(maxCap: maxOutputTokens)
        }
        await storage.lastResource.upsert(
            instanceId: instanceId,
            resourceID: resourceID,
            params: params
        )
    }
}
