import Foundation

extension SetupSessionsClientImplementation {
    func loadModelSupport() async throws -> STTModelSupport {
        let provider = try await requireProvider(for: .stt)
        return try await withSttSession { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<STTModelSupport, Error> {
                try await waitForModelSupport(stream: stream, requestID: requestID)
            }

            do {
                try await session.listModels(SttModelListRequest(requestID: requestID))
                let support = try await waiter.value
                logger.debug(
                    "STT model support completed",
                    metadata: metadata(provider: provider, requestID: requestID)
                )
                let inventory = support.supportedModels.map {
                    CapabilityInventoryItem.sttModel(
                        id: $0,
                        isDefault: $0 == support.defaultModel
                    )
                }
                await capabilitySessions.updateInventory(.stt, inventory)
                return support
            } catch {
                waiter.cancel()
                logger.warning(
                    "STT model support failed",
                    metadata: metadata(provider: provider, requestID: requestID, error: error)
                )
                throw error
            }
        }
    }

    func downloadModel(
        modelID: String,
        useBackgroundSession: Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let provider = try await requireProvider(for: .stt)
        return try await withSttSession { session in
            guard let provisioning = await session.modelProvisioning() else {
                throw CapabilityError(
                    code: .capabilityUnavailable,
                    message: "STT capability does not support provisioning"
                )
            }

            var metadata: [String: JSONValue] = [:]
            metadata["useBackgroundSession"] = .bool(useBackgroundSession)

            let request = ModelProvisioningRequest(modelID: modelID, metadata: metadata)
            let router = ModelProvisioningRouter(capability: provisioning)
            let stream = try router.route(
                request,
                storageKind: provider.storageKind,
                connectionType: provider.connectionType
            )

            logger.debug(
                "STT download started",
                metadata: [
                    "providerId": .string(provider.id.uuidString),
                    "modelID": .string(modelID)
                ]
            )

            do {
                let location = try await consumeProvisioningStream(stream, onProgress: onProgress)
                logger.debug(
                    "STT download completed",
                    metadata: [
                        "providerId": .string(provider.id.uuidString),
                        "modelID": .string(modelID)
                    ]
                )
                return location
            } catch {
                logger.warning(
                    "STT download failed",
                    metadata: [
                        "providerId": .string(provider.id.uuidString),
                        "modelID": .string(modelID),
                        "error": .string(String(describing: error))
                    ]
                )
                throw error
            }
        }
    }

    func withSttSession<R: Sendable>(
        _ body: @escaping @Sendable (SttSession) async throws -> R
    ) async throws -> R {
        let box = SessionResultBox<R>()
        try await capabilitySessions.withSttSession { session, _ in
            await box.run {
                try await body(session)
            }
        }
        return try await box.resolve(capability: .stt)
    }

    func waitForModelSupport(
        stream: AsyncStream<SttSessionEvent>,
        requestID: UUID
    ) async throws -> STTModelSupport {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .modelSupportResponse(let response):
                guard response.requestID == requestID else { continue }
                return response.support
            case .error(let error):
                throw CapabilityError(code: .unknown, message: error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "STT capability disconnected"
                throw CapabilityError(code: .unknown, message: reason)
            case .connected:
                continue

            case .transcription:
                continue
            }
        }
        throw CapabilityError(code: .unknown, message: "STT model support response missing")
    }

    func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .started:
                continue
            case .progress(let progress):
                if let fraction = progress.fractionCompleted {
                    onProgress(fraction)
                }
            case .completed(let model):
                guard let location = model.location else {
                    throw CapabilityError(
                        code: .unknown,
                        message: "Provisioning completed without location"
                    )
                }
                return location
            case .failed(let error):
                throw CapabilityError(providerError: error)
            case .cancelled:
                throw CancellationError()
            }
        }
        throw CapabilityError(
            code: .unknown,
            message: "Provisioning finished without completion"
        )
    }
}
