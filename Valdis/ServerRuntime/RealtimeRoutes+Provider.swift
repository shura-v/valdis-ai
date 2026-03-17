import Foundation
import Logging
import Vapor

extension RealtimeRoutes {
    @MainActor
    internal func handleProbe(_ req: ProviderProbeRequestEvent, ws: WebSocket) async throws {
        guard let capability = Capability(rawValue: req.capability) else {
            let payload = RealtimeErrorPayload.from(
                appError: AppError(code: .inference(.invalidRequest)),
                fallbackDetails: [
                    "capability": req.capability,
                    "request_id": req.request_id
                ]
            )
            await emitError(
                payload.message,
                ws: ws,
                clientId: nil,
                requestId: req.request_id,
                details: payload.details
            )
            return
        }

        switch capability {
        case .llm:
            let activeStateResult = await resolveActiveLlmState(requireConnected: true)
            guard case let .success(state) = activeStateResult, let providerSnapshot = state.provider else {
                let routeAppError: AppError
                switch activeStateResult {
                case let .failure(error):
                    routeAppError = appError(for: error)
                case .success:
                    routeAppError = AppError(code: .server(.localRuntimeUnavailable))
                }
                let payload = RealtimeErrorPayload.from(
                    appError: routeAppError,
                    fallbackDetails: [
                        "capability": req.capability,
                        "request_id": req.request_id
                    ]
                )
                await emitError(
                    payload.message,
                    ws: ws,
                    clientId: nil,
                    requestId: req.request_id,
                    details: payload.details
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
                let routeAppError: AppError
                if let routeError = error as? RealtimeRoutesError {
                    routeAppError = appError(for: routeError)
                } else {
                    routeAppError = AppError.from(error)
                }
                let payload = RealtimeErrorPayload.from(
                    appError: routeAppError,
                    fallbackDetails: [
                        "capability": req.capability,
                        "request_id": req.request_id,
                        "error": String(describing: error)
                    ]
                )
                await emitError(
                    payload.message,
                    ws: ws,
                    clientId: nil,
                    requestId: req.request_id,
                    details: payload.details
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
        let errorPayload: RealtimeErrorPayload?
        if let state = await fetchConnectedLlmState(), let provider = state.provider {
            let requestID = UUID(uuidString: req.request_id) ?? UUID()
            do {
                let fetchedModels = try await fetchModelList(for: provider, requestID: requestID)
                models = fetchedModels
                errorPayload = nil
            } catch {
                let routeAppError: AppError
                if let routeError = error as? RealtimeRoutesError {
                    routeAppError = appError(for: routeError)
                } else {
                    routeAppError = AppError.from(error)
                }
                models = []
                errorPayload = RealtimeErrorPayload.from(
                    appError: routeAppError,
                    requestID: req.request_id
                )
                logger.warning(
                    "Failed to load provider tags",
                    metadata: [
                        "requestId": .string(req.request_id),
                        "error": .string(routeAppError.userFacingMessage)
                    ]
                )
            }
        } else {
            models = []
            errorPayload = nil
        }
        let out = ProviderTagsResponseEvent(
            request_id: req.request_id,
            data: models.map { TagInfo(id: $0.id) },
            error: errorPayload
        )
        var metadata: Logger.Metadata = [
            "requestId": .string(req.request_id),
            "modelCount": .stringConvertible(models.count)
        ]
        if let errorPayload {
            metadata["error"] = .string(errorPayload.message)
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
        var fallbackDetails: [String: String] = [
            "conversation_id": conversationId.uuidString,
            "type": eventType.rawValue,
            "request_id": requestId.uuidString
        ]
        if let responseId {
            fallbackDetails["response_id"] = responseId.uuidString
        }
        if case let .notReady(phase) = error {
            fallbackDetails["phase"] = phase.rawValue
        }
        if case let .serverBackedProvider(kind) = error {
            fallbackDetails["provider_kind"] = kind.rawValue
        }
        let payload = RealtimeErrorPayload.from(
            appError: appError(for: error),
            fallbackDetails: fallbackDetails
        )
        await emitError(
            payload.message,
            ws: nil,
            clientId: clientId,
            conversationId: conversationId,
            requestId: requestId.uuidString,
            details: payload.details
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
    ) async throws -> [LlmModel] {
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
                        continuation.resume(returning: models)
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

private extension RealtimeRoutes {
    func appError(for error: ActiveLlmStateError) -> AppError {
        switch error {
        case .notSelected:
            return AppError(code: .server(.localRuntimeUnavailable))
        case .notReady:
            return AppError(code: .server(.localRuntimeNotReady))
        case .connectionRequired:
            return AppError(code: .server(.localRuntimeUnavailable))
        case .serverBackedProvider:
            return AppError(code: .server(.localRuntimeRequired))
        }
    }

    func appError(for error: RealtimeRoutesError) -> AppError {
        switch error {
        case .sessionUnavailable:
            return AppError(code: .server(.localRuntimeUnavailable))
        case .providerMismatch:
            return AppError(code: .realtime(.sessionProviderMismatch))
        }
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
