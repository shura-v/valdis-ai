import Foundation

extension SetupSessionsClientImplementation {
    func listModels(provider: ProviderSnapshot, forceRefresh: Bool) async throws -> [String] {
        try await ensureCapability(provider: provider, expected: .llm)
        return try await withLlmSession(provider: provider) { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<[String], Error> {
                try await waitForModelList(stream: stream, requestID: requestID)
            }

            do {
                try await session.listModels(LlmModelListRequest(requestID: requestID))
                let models = try await withTimeout(
                    duration: sessionPolicy.requestTimeout,
                    message: "Timed out waiting for model list"
                ) {
                    try await waiter.value
                }
                logger.debug(
                    "LLM model list completed",
                    metadata: metadata(provider: provider, requestID: requestID)
                )
                return models
            } catch {
                waiter.cancel()
                logger.warning(
                    "LLM model list failed",
                    metadata: metadata(provider: provider, requestID: requestID, error: error)
                )
                throw error
            }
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

    func waitForModelList(
        stream: AsyncStream<LlmSessionEvent>,
        requestID: UUID
    ) async throws -> [String] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .providerTagsResponse(let response):
                guard response.requestID == requestID.uuidString else { continue }
                return response.models.map(\.id)
            case .error(let error):
                throw ProviderError.operationFailed(error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "Provider disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Model list response missing")
    }
}
