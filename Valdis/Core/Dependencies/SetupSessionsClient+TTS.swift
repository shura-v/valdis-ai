import Foundation

extension SetupSessionsClientImplementation {
    func listVoices(forceRefresh: Bool) async throws -> [CapabilityInventoryItem] {
        let provider = try await requireProvider(for: .tts)
        if forceRefresh, provider.providerKind == .apple, let appleVoices {
            await appleVoices.invalidateVoiceCache()
        }

        return try await withTtsSession { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<[TTSVoice], Error> {
                try await waitForVoiceList(stream: stream, requestID: requestID)
            }

            do {
                try await session.listModels(TtsModelListRequest(requestID: requestID))
                let voices = try await waiter.value
                logger.debug(
                    "TTS voice list completed",
                    metadata: metadata(provider: provider, requestID: requestID)
                )
                let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }
                await capabilitySessions.updateInventory(.tts, inventory)
                return inventory
            } catch {
                waiter.cancel()
                logger.warning(
                    "TTS voice list failed",
                    metadata: metadata(provider: provider, requestID: requestID, error: error)
                )
                throw error
            }
        }
    }

    func withTtsSession<R: Sendable>(
        _ body: @escaping @Sendable (TtsSession) async throws -> R
    ) async throws -> R {
        let box = SessionResultBox<R>()
        await capabilitySessions.withTtsSession(nil) { session in
            await box.run {
                try await body(session)
            }
        }
        return try await box.resolve(capability: .tts)
    }

    func waitForVoiceList(
        stream: AsyncStream<TtsSessionEvent>,
        requestID: UUID
    ) async throws -> [TTSVoice] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .voiceListResponse(let response):
                guard response.requestID == requestID else { continue }
                return response.voices
            case .error(let error):
                throw ProviderError.operationFailed(error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "TTS capability disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Voice list response missing")
    }
}
