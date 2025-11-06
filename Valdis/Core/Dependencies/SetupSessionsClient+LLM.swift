import Foundation

extension SetupSessionsClientImplementation {
    func listModels(provider: ProviderSnapshot, forceRefresh: Bool) async throws -> [String] {
        try await ensureCapability(provider: provider, expected: .llm)
        return try await withLlmSession(provider: provider) { session in
            try await session.listModels(LlmModelListRequest(requestID: UUID()))
        }
    }

    func withLlmSession<R: Sendable>(
        provider: ProviderSnapshot,
        _ body: @escaping @Sendable (LlmSession) async throws -> R
    ) async throws -> R {
        let box = SessionResultBox<R>()
        await capabilitySessions.withLlmSession(nil) { session in
            await box.run {
                try await body(session)
            }
        }
        return try await box.resolve(capability: .llm)
    }

}
