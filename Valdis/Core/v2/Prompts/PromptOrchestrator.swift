import Dependencies
import Foundation

struct PromptOrchestratorConfig: Sendable {
    struct TokenCounter: Sendable {
        var count: @Sendable (_ value: String) async -> Int?

        init(count: @escaping @Sendable (_ value: String) async -> Int?) {
            self.count = count
        }
    }

    var historyLimit: Int
    var contextWindowTokens: Int
    var tokenizer: TokenCounter

    init(
        historyLimit: Int = 40,
        contextWindowTokens: Int,
        tokenizer: TokenCounter = .noOp
    ) {
        self.historyLimit = historyLimit
        self.contextWindowTokens = contextWindowTokens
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
        config: PromptOrchestratorConfig
    ) async -> PromptEnvelope {
        let systemPrompts = makeSystemPrompts(
            mode: mode,
            language: language,
            userCustomPrompt: params?.userCustomPrompt
        )
        var historyChunks = makeHistoryChunks(
            history,
            historyLimit: config.historyLimit,
            params: params
        )
        if let trailingPrompt = trailingPromptChunk(
            mode: mode,
            language: language
        ) {
            historyChunks.append(trailingPrompt)
        }
        let numKeep = await computeNumKeepTokens(
            systemPrompts: systemPrompts,
            params: params,
            config: config
        )
        return PromptEnvelope(
            mode: mode,
            language: .appPreferred,
            systemPrompts: systemPrompts,
            history: historyChunks,
            numKeepTokens: numKeep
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

private extension PromptOrchestrator {
    func makeSystemPrompts(
        mode: PromptMode,
        language: String,
        userCustomPrompt: String?
    ) -> [PromptChunk] {
        var prompts: [PromptChunk] = []

        if let global = sanitized(promptTemplates.globalPrompt(language)) {
            prompts.append(PromptChunk(role: .system, content: global))
        }

        if let modePrompt = modePrompt(mode: mode, language: language) {
            prompts.append(PromptChunk(role: .system, content: modePrompt))
        }

        if shouldIncludeUserCustomPrompt(mode: mode),
           let custom = sanitized(userCustomPrompt) {
            prompts.append(PromptChunk(role: .system, content: custom))
        }

        return prompts
    }

    func modePrompt(mode: PromptMode, language: String) -> String? {
        switch mode {
        case .text:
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

    func makeHistoryChunks(
        _ history: [MessageSnapshot],
        historyLimit: Int,
        params: LLMParams?
    ) -> [PromptChunk] {
        let limit = params?.maxContextMessages ?? historyLimit
        let effectiveLimit = limit > 0 ? min(historyLimit, limit) : historyLimit
        let constrainedHistory: [MessageSnapshot]
        if effectiveLimit > 0, history.count > effectiveLimit {
            constrainedHistory = Array(history.suffix(effectiveLimit))
        } else {
            constrainedHistory = history
        }

        var chunks: [PromptChunk] = []
        chunks.reserveCapacity(constrainedHistory.count)

        for snapshot in constrainedHistory {
            let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            switch snapshot.role {
            case .user:
                chunks.append(PromptChunk(role: .user, content: trimmed))
            case .assistant:
                chunks.append(PromptChunk(role: .assistant, content: trimmed))
            }
        }

        return chunks
    }

    func computeNumKeepTokens(
        systemPrompts: [PromptChunk],
        params: LLMParams?,
        config: PromptOrchestratorConfig
    ) async -> Int? {
        guard let contextTokens = resolvedContextWindowTokens(
            params: params,
            transportContextTokens: config.contextWindowTokens
        ), contextTokens > 0 else {
            return nil
        }
        let text = systemPrompts.map(\.content).joined(separator: "\n\n")
        let tokenCount = await config.tokenizer.count(text) ?? 0
        let padded = tokenCount > 0 ? tokenCount + 64 : tokenCount
        return min(padded, contextTokens / 2)
    }

    func resolvedContextWindowTokens(
        params: LLMParams?,
        transportContextTokens: Int
    ) -> Int? {
        if let override = params?.contextWindowTokens, override > 0 {
            return override
        }
        return transportContextTokens > 0 ? transportContextTokens : nil
    }
}
