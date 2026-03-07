import Dependencies
import Foundation

enum PromptConfigResolverFactory {
    static func make(
        tokenCounter: TokenCounterClient
    ) -> @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? {
        { provider, params in
            guard let provider else { return nil }
            let defaultTokens: Int?
            switch provider.kind {
            case .apple:
                defaultTokens = ProviderDefaults.LLM.Apple.maxPromptTokens
            case .ollama:
                defaultTokens = ProviderDefaults.LLM.Ollama.maxPromptTokens
            default:
                defaultTokens = ProviderDefaults.LLM.safeMinimumPromptTokens
            }
            guard let resolvedTokens = params?.maxPromptTokens.flatMap({ $0 > 0 ? $0 : nil }) ?? defaultTokens else {
                return nil
            }
            return PromptOrchestratorConfig(
                maxPromptTokens: resolvedTokens,
                tokenizer: .init { value in
                    await tokenCounter.count(value)
                }
            )
        }
    }
}

struct PromptOrchestratorConfig: Sendable {
    struct TokenCounter: Sendable {
        var count: @Sendable (_ value: String) async -> Int?

        init(count: @escaping @Sendable (_ value: String) async -> Int?) {
            self.count = count
        }
    }

    var maxPromptTokens: Int
    var tokenizer: TokenCounter

    init(
        maxPromptTokens: Int,
        tokenizer: TokenCounter = .noOp
    ) {
        self.maxPromptTokens = maxPromptTokens
        self.tokenizer = tokenizer
    }
}

extension PromptOrchestratorConfig.TokenCounter {
    static let noOp = Self { _ in 0 }
}

struct PromptOrchestrator: Sendable {
    var promptTemplates: PromptTemplateClient

    init(promptTemplates: PromptTemplateClient) {
        self.promptTemplates = promptTemplates
    }

    func makeEnvelope(
        mode: PromptMode,
        language: String,
        history: [MessageSnapshot],
        params: LLMParams?,
        globalSystemPrompt: String?,
        config: PromptOrchestratorConfig,
        provider: ProviderSnapshot? = nil
    ) async -> PromptEnvelope {
        let systemPrompts = makeSystemPrompts(
            mode: mode,
            language: language,
            globalSystemPrompt: globalSystemPrompt,
            provider: provider
        )
        let trailingPrompt = trailingPromptChunk(
            mode: mode,
            language: language
        )
        let historyChunks = await trimHistoryByTokens(
            systemPrompts: systemPrompts,
            history: makeHistoryChunks(history),
            trailingPrompt: trailingPrompt,
            params: params,
            config: config
        )
        let numKeep = await computeNumKeepTokens(
            systemPrompts: systemPrompts,
            params: params,
            config: config
        )
        let systemTokenCount = await totalTokens(
            for: systemPrompts,
            tokenizer: config.tokenizer
        )
        let historyTokenCount = await totalTokens(
            for: historyChunks,
            tokenizer: config.tokenizer
        )
        return PromptEnvelope(
            mode: mode,
            language: .appPreferred,
            systemPrompts: systemPrompts,
            history: historyChunks,
            numKeepTokens: numKeep,
            tokenCount: systemTokenCount + historyTokenCount
        )
    }

    func countTokensForEstimation(
        mode: PromptMode,
        language: PromptLanguage,
        systemPrompts: [PromptChunk],
        transcriptHistory: [PromptChunk],
        trailingPrompt: PromptChunk? = nil,
        config: PromptOrchestratorConfig
    ) async -> Int {
        let envelope = await makeEnvelopeForEstimation(
            mode: mode,
            language: language,
            systemPrompts: systemPrompts,
            historyChunks: transcriptHistory,
            trailingPrompt: trailingPrompt,
            config: config
        )
        return envelope.tokenCount ?? 0
    }

    func countTokensForEstimation(
        mode: PromptMode,
        language: PromptLanguage,
        systemPrompts: [PromptChunk],
        snapshots: [MessageSnapshot],
        trailingPrompt: PromptChunk? = nil,
        config: PromptOrchestratorConfig
    ) async -> Int {
        let historyChunks = makeHistoryChunksForEstimation(snapshots)
        let envelope = await makeEnvelopeForEstimation(
            mode: mode,
            language: language,
            systemPrompts: systemPrompts,
            historyChunks: historyChunks,
            trailingPrompt: trailingPrompt,
            config: config
        )
        return envelope.tokenCount ?? 0
    }

    private func makeEnvelopeForEstimation(
        mode: PromptMode,
        language: PromptLanguage,
        systemPrompts: [PromptChunk],
        historyChunks: [PromptChunk],
        trailingPrompt: PromptChunk?,
        config: PromptOrchestratorConfig
    ) async -> PromptEnvelope {
        var promptHistory = historyChunks
        if let trailingPrompt {
            promptHistory.append(trailingPrompt)
        }

        let systemTokenCount = await totalTokens(
            for: systemPrompts,
            tokenizer: config.tokenizer
        )
        let historyTokenCount = await totalTokens(
            for: promptHistory,
            tokenizer: config.tokenizer
        )

        return PromptEnvelope(
            mode: mode,
            language: language,
            systemPrompts: systemPrompts,
            history: promptHistory,
            numKeepTokens: nil,
            tokenCount: systemTokenCount + historyTokenCount
        )
    }
}

extension PromptOrchestrator {
    static let unimplemented = Self(promptTemplates: .unimplemented)
    static let testValue = Self(promptTemplates: .testValue)
}

private enum PromptOrchestratorKey: DependencyKey, TestDependencyKey {
    static let liveValue = PromptOrchestrator.unimplemented
    static let testValue = PromptOrchestrator.testValue
    static let previewValue = PromptOrchestrator.testValue
}

extension DependencyValues {
    var promptOrchestrator: PromptOrchestrator {
        get { self[PromptOrchestratorKey.self] }
        set { self[PromptOrchestratorKey.self] = newValue }
    }
}

extension PromptOrchestrator {
    func makeSystemPrompts(
        mode: PromptMode,
        language: String,
        globalSystemPrompt: String?,
        provider: ProviderSnapshot?
    ) -> [PromptChunk] {
        var prompts: [PromptChunk] = []

        if let global = sanitized(promptTemplates.globalPrompt(language)) {
            prompts.append(PromptChunk(role: .system, content: global))
        }

        if let modePrompt = modePrompt(mode: mode, language: language, provider: provider) {
            prompts.append(PromptChunk(role: .system, content: modePrompt))
        }

        if shouldIncludeUserCustomPrompt(mode: mode),
           let custom = sanitized(globalSystemPrompt) {
            prompts.append(PromptChunk(role: .system, content: custom))
        }

        return prompts
    }

    func modePrompt(mode: PromptMode, language: String, provider: ProviderSnapshot?) -> String? {
        switch mode {
        case .text:
            if provider?.kind == .apple {
                return sanitized(promptTemplates.appleTextPrompt(language))
            }
            return sanitized(promptTemplates.textPrompt(language))
        case .voice:
            return sanitized(promptTemplates.voicePrompt(language))
        case .title:
            return nil
        }
    }

    func trailingPromptChunk(
        mode: PromptMode,
        language: String
    ) -> PromptChunk? {
        guard mode == .title,
              let content = sanitized(promptTemplates.titlePrompt(language)) else {
            return nil
        }
        return PromptChunk(role: .user, content: content)
    }

    func shouldIncludeUserCustomPrompt(mode: PromptMode) -> Bool {
        switch mode {
        case .title:
            return false
        case .text, .voice:
            return true
        }
    }

    func sanitized(_ prompt: String?) -> String? {
        guard let prompt else { return nil }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func makeHistoryChunks(_ history: [MessageSnapshot]) -> [PromptChunk] {
        var chunks: [PromptChunk] = []
        chunks.reserveCapacity(history.count)

        for snapshot in history {
            guard snapshot.kind == .chat else { continue }
            let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch snapshot.role {
            case .user:
                guard trimmed.isEmpty == false || snapshot.attachmentIDs.isEmpty == false else { continue }
                chunks.append(
                    PromptChunk(
                        role: .user,
                        content: trimmed,
                        attachmentIDs: snapshot.attachmentIDs
                    )
                )
            case .assistant:
                guard trimmed.isEmpty == false else { continue }
                chunks.append(PromptChunk(role: .assistant, content: trimmed))
            }
        }

        return chunks
    }

    func makeHistoryChunksForEstimation(_ history: [MessageSnapshot]) -> [PromptChunk] {
        var chunks: [PromptChunk] = []
        chunks.reserveCapacity(history.count)

        for snapshot in history {
            switch snapshot.role {
            case .user:
                chunks.append(PromptChunk(role: .user, content: snapshot.text))
            case .assistant:
                chunks.append(PromptChunk(role: .assistant, content: snapshot.text))
            }
        }

        return chunks
    }

    func computeNumKeepTokens(
        systemPrompts: [PromptChunk],
        params: LLMParams?,
        config: PromptOrchestratorConfig
    ) async -> Int? {
        guard let promptTokenLimit = resolvedMaxPromptTokens(
            params: params,
            transportPromptTokens: config.maxPromptTokens
        ), promptTokenLimit > 0 else {
            return nil
        }
        let text = systemPrompts.map(\.content).joined(separator: "\n\n")
        let tokenCount = await config.tokenizer.count(text) ?? 0
        let padded = tokenCount > 0 ? tokenCount + 64 : tokenCount
        return min(padded, promptTokenLimit / 2)
    }

    func resolvedMaxPromptTokens(
        params: LLMParams?,
        transportPromptTokens: Int
    ) -> Int? {
        if let override = params?.maxPromptTokens, override > 0 {
            return override
        }
        return transportPromptTokens > 0 ? transportPromptTokens : nil
    }

    func trimHistoryByTokens(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        trailingPrompt: PromptChunk?,
        params: LLMParams?,
        config: PromptOrchestratorConfig
    ) async -> [PromptChunk] {
        guard let promptTokenLimit = resolvedMaxPromptTokens(
            params: params,
            transportPromptTokens: config.maxPromptTokens
        ), promptTokenLimit > 0 else {
            var passthrough = history
            if let trailingPrompt {
                passthrough.append(trailingPrompt)
            }
            return passthrough
        }

        let systemTokenCount = await totalTokens(for: systemPrompts, tokenizer: config.tokenizer)
        let trailingTokenCount: Int
        if let trailingPrompt {
            trailingTokenCount = await tokenCount(for: trailingPrompt, tokenizer: config.tokenizer)
        } else {
            trailingTokenCount = 0
        }

        var total = systemTokenCount + trailingTokenCount
        var trimmedHistory: [PromptChunk] = []

        for chunk in history.reversed() {
            let chunkTokens = await tokenCount(for: chunk, tokenizer: config.tokenizer)
            if total + chunkTokens > promptTokenLimit {
                // Keep at least one history message even if it exceeds the local prompt limit;
                // Ollama will apply its own truncation rules afterward.
                if trimmedHistory.isEmpty {
                    trimmedHistory.append(chunk)
                    total += chunkTokens
                }
                break
            } else {
                trimmedHistory.append(chunk)
                total += chunkTokens
            }
        }

        let orderedHistory = Array(trimmedHistory.reversed())
        if let trailingPrompt {
            return orderedHistory + [trailingPrompt]
        }
        return orderedHistory
    }

    func tokenCount(
        for chunk: PromptChunk,
        tokenizer: PromptOrchestratorConfig.TokenCounter
    ) async -> Int {
        await tokenizer.count(chunk.content) ?? 0
    }

    func totalTokens(
        for chunks: [PromptChunk],
        tokenizer: PromptOrchestratorConfig.TokenCounter
    ) async -> Int {
        var total = 0
        for chunk in chunks {
            total += await tokenCount(for: chunk, tokenizer: tokenizer)
        }
        return total
    }
}
