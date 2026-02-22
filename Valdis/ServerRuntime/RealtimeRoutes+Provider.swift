import Foundation
import Logging
import Vapor

extension RealtimeRoutes {
    @MainActor
    internal func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        guard let capability = Capability(rawValue: req.capability) else {
            await emitError(
                "Unsupported capability",
                ws: ws,
                clientId: nil,
                details: [
                    "capability": req.capability,
                    "request_id": req.request_id
                ]
            )
            return
        }

        switch capability {
        case .llm:
            guard let state = await fetchConnectedLlmState(), let providerSnapshot = state.provider else {
                await emitError(
                    "LLM provider not ready",
                    ws: ws,
                    clientId: nil,
                    details: [
                        "capability": req.capability,
                        "request_id": req.request_id
                    ]
                )
                return
            }

            do {
                let requestID = UUID(uuidString: req.request_id) ?? UUID()
                _ = try await fetchModelList(for: providerSnapshot, requestID: requestID)
                let out = ProviderProbeResponseEvent(
                    request_id: req.request_id,
                    capability: req.capability,
                    ok: true
                )
                try await ws.emit(out, logger: logger)
            } catch {
                await emitError(
                    "Probe failed",
                    ws: ws,
                    clientId: nil,
                    details: [
                        "capability": req.capability,
                        "request_id": req.request_id,
                        "error": String(describing: error)
                    ]
                )
            }
        case .stt, .tts:
            let out = ProviderProbeResponseEvent(
                request_id: req.request_id,
                capability: req.capability,
                ok: true
            )
            try await ws.emit(out, logger: logger)
        }
    }

    @MainActor
    internal func handleTagsRequest(_ req: ProviderTagsRequestEvent, ws: WebSocket) async throws {
        let models: [LlmModel]
        var warning: String?
        if let state = await fetchConnectedLlmState(), let provider = state.provider {
            let requestID = UUID(uuidString: req.request_id) ?? UUID()
            do {
                let (fetchedModels, fetchedWarning) = try await fetchModelList(for: provider, requestID: requestID)
                models = fetchedModels
                warning = fetchedWarning
            } catch {
                models = []
                warning = String(describing: error)
                logger.warning(
                    "Failed to load provider tags",
                    metadata: [
                        "requestId": .string(req.request_id),
                        "error": .string(warning!)
                    ]
                )
            }
        } else {
            models = []
        }
        let out = ProviderTagsResponseEvent(
            request_id: req.request_id,
            data: models.map { TagInfo(id: $0.id) },
            error: warning
        )
        var metadata: Logger.Metadata = [
            "requestId": .string(req.request_id),
            "modelCount": .stringConvertible(models.count)
        ]
        if let warning {
            metadata["warning"] = .string(warning)
        }
        try await ws.emit(
            out,
            logger: logger,
            metadata: metadata
        )
    }

    @MainActor
    internal func validateActiveLlmState(
        clientId: UUID,
        eventType: RealtimeEventType,
        conversationId: UUID,
        requestId: UUID,
        responseId: UUID?,
        requireConnected: Bool = true
    ) async -> SessionState? {
        let result = await resolveActiveLlmState(requireConnected: requireConnected)
        switch result {
        case let .success(state):
            return state
        case let .failure(error):
            await emitSessionError(
                error,
                clientId: clientId,
                conversationId: conversationId,
                eventType: eventType,
                requestId: requestId,
                responseId: responseId
            )
            return nil
        }
    }

    @MainActor
    internal func emitSessionError(
        _ error: ActiveLlmStateError,
        clientId: UUID,
        conversationId: UUID,
        eventType: RealtimeEventType,
        requestId: UUID,
        responseId: UUID?
    ) async {
        var details: [String: String] = [
            "conversation_id": conversationId.uuidString,
            "type": eventType.rawValue,
            "request_id": requestId.uuidString
        ]
        if let responseId {
            details["response_id"] = responseId.uuidString
        }
        if case let .notReady(phase) = error {
            details["phase"] = phase.rawValue
        }
        if case let .serverBackedProvider(kind) = error {
            details["provider_kind"] = kind.rawValue
        }
        await emitError(
            error.errorDescription ?? "LLM session unavailable",
            ws: nil,
            clientId: clientId,
            conversationId: conversationId,
            details: details
        )
    }

    internal func resolveActiveLlmState(requireConnected: Bool) async -> Result<SessionState, ActiveLlmStateError> {
        guard let state = await capabilitySessions.current(.llm) else {
            return .failure(.notSelected)
        }
        guard let provider = state.provider else {
            return .failure(.notSelected)
        }
        guard provider.conversationAuthority.isServerBacked == false else {
            return .failure(.serverBackedProvider(provider.providerKind))
        }

        if requireConnected {
            guard state.phase == .connected else {
                return .failure(.notReady(state.phase))
            }
        } else {
            guard state.phase != .failed else {
                return .failure(.notReady(state.phase))
            }
        }
        return .success(state)
    }

    internal func fetchModelList(
        for provider: ProviderSnapshot,
        requestID: UUID
    ) async throws -> ([LlmModel], String?) {
        try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    try await capabilitySessions.withLlmSession { session, state in
                        guard let activeProvider = state.provider else {
                            continuation.resume(throwing: RealtimeRoutesError.sessionUnavailable)
                            return
                        }
                        guard activeProvider.id == provider.id else {
                            continuation.resume(
                                throwing: RealtimeRoutesError.providerMismatch(
                                    expected: provider.id,
                                    actual: activeProvider.id
                                )
                            )
                            return
                        }
                        let models = try await session.listModels(
                            LlmModelListRequest(requestID: requestID)
                        )
                        let warning = await session.modelListError(for: requestID)
                        continuation.resume(returning: (models, warning))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    internal func fetchConnectedLlmState() async -> SessionState? {
        guard let state = await capabilitySessions.current(.llm),
              state.phase == .connected else {
            return nil
        }
        return state
    }
}

internal enum ActiveLlmStateError: LocalizedError {
    case notSelected
    case notReady(SessionPhase)
    case connectionRequired
    case serverBackedProvider(ProviderKind)

    var errorDescription: String? {
        switch self {
        case .notSelected:
            return "LLM provider not selected."
        case let .notReady(phase):
            return "LLM session not ready (phase: \(phase.rawValue))."
        case .connectionRequired:
            return "LLM session requires an active realtime connection."
        case let .serverBackedProvider(kind):
            return "Provider \(kind.rawValue) is server-backed and must use the remote pipeline."
        }
    }
}

internal enum RealtimeRoutesError: LocalizedError {
    case sessionUnavailable
    case providerMismatch(expected: UUID, actual: UUID)

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable:
            return "LLM session is not available."
        case let .providerMismatch(expected, actual):
            return "Active LLM provider changed (expected \(expected.uuidString), received \(actual.uuidString))."
        }
    }
}
