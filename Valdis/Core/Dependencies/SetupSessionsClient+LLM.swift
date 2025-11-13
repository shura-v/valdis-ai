import Foundation

extension SetupSessionsClientImplementation {
    func listModels(forceRefresh _: Bool) async throws -> [CapabilityInventoryItem] {
        _ = try await requireProvider(for: .llm)
        let models = try await withLlmSession { session in
            try await session.listModels(LlmModelListRequest(requestID: UUID()))
        }
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        await capabilitySessions.updateInventory(.llm, inventory)
        return inventory
    }

    func withLlmSession<R: Sendable>(
        _ body: @escaping @Sendable (LlmSession) async throws -> R
    ) async throws -> R {
        let box = SessionResultBox<R>()
        try await capabilitySessions.withLlmSession { session, _ in
            await box.run {
                try await body(session)
            }
        }
        return try await box.resolve(capability: .llm)
    }

}
