import Foundation
import Logging

extension CapabilitySessionRegistry {
    private func startTrackedToolExecutionTask(
        capability: Capability,
        requestID: UUID? = nil,
        operation: @escaping @Sendable () async -> Void
    ) {
        if let requestID,
           transportToolExecutionTaskIDsByRequestID[capability]?[requestID] != nil {
            return
        }
        if let requestID,
           transportAbortedToolRequestIDs[capability]?.remove(requestID) != nil {
            if transportAbortedToolRequestIDs[capability]?.isEmpty == true {
                transportAbortedToolRequestIDs[capability] = nil
            }
            return
        }
        let taskID = UUID()
        let task = Task<Void, Never> { [weak self] in
            await operation()
            await self?.finishTrackedToolExecutionTask(
                capability: capability,
                taskID: taskID,
                requestID: requestID
            )
        }
        transportToolExecutionTasks[capability, default: [:]][taskID] = task
        if let requestID {
            transportToolExecutionTaskIDsByRequestID[capability, default: [:]][requestID] = taskID
        }
    }

    private func finishTrackedToolExecutionTask(
        capability: Capability,
        taskID: UUID,
        requestID: UUID?
    ) {
        transportToolExecutionTasks[capability]?[taskID] = nil
        if transportToolExecutionTasks[capability]?.isEmpty == true {
            transportToolExecutionTasks[capability] = nil
        }
        if let requestID {
            transportToolExecutionTaskIDsByRequestID[capability]?[requestID] = nil
            if transportToolExecutionTaskIDsByRequestID[capability]?.isEmpty == true {
                transportToolExecutionTaskIDsByRequestID[capability] = nil
            }
        }
    }

    private func cancelTrackedToolExecutionTasks(for capability: Capability) {
        let tasks = Array(
            transportToolExecutionTasks.removeValue(forKey: capability)?.values ?? [:].values
        )
        transportToolExecutionTaskIDsByRequestID[capability] = nil
        transportAbortedToolRequestIDs[capability] = nil
        tasks.forEach { $0.cancel() }
    }

    private func cancelTrackedToolExecutionTask(
        for capability: Capability,
        requestID: UUID
    ) {
        guard let taskID = transportToolExecutionTaskIDsByRequestID[capability]?[requestID],
              let task = transportToolExecutionTasks[capability]?[taskID] else {
            transportAbortedToolRequestIDs[capability, default: []].insert(requestID)
            return
        }
        transportToolExecutionTaskIDsByRequestID[capability]?[requestID] = nil
        if transportToolExecutionTaskIDsByRequestID[capability]?.isEmpty == true {
            transportToolExecutionTaskIDsByRequestID[capability] = nil
        }
        transportToolExecutionTasks[capability]?[taskID] = nil
        if transportToolExecutionTasks[capability]?.isEmpty == true {
            transportToolExecutionTasks[capability] = nil
        }
        task.cancel()
    }

    internal func startTransportObserver(
        capability: Capability,
        transport: any TransportConnection
    ) {
        stopTransportObserver(for: capability)
        transportMonitorTasks[capability] = Task { [weak self] in
            guard let self else { return }
            self.logger.debug(
                "transport_monitor_started",
                metadata: ["capability": .string(capability.rawValue)]
            )
            let events = transport.events()
            for await event in events {
                guard Task.isCancelled == false else { break }
                await self.handleTransportEvent(
                    capability: capability,
                    transport: transport,
                    event: event
                )
            }
        }
    }

    internal func stopTransportObserver(for capability: Capability) {
        guard let task = transportMonitorTasks.removeValue(forKey: capability) else { return }
        task.cancel()
        cancelTrackedToolExecutionTasks(for: capability)
        logger.debug(
            "transport_monitor_stopped",
            metadata: ["capability": .string(capability.rawValue)]
        )
    }

    internal func handleTransportEvent(
        capability: Capability,
        transport: any TransportConnection,
        event: RealtimeSessionEvent
    ) async {
        if case let .message(envelope) = event {
            if capability == .llm,
               envelope.type == .toolExecuteRequest,
               let request = envelope.decode(ToolExecuteRequestEvent.self),
               let handler = toolExecuteRequestHandler {
                startTrackedToolExecutionTask(capability: capability, requestID: request.request_id) {
                    await handler(request, transport)
                }
            } else if capability == .llm,
                      envelope.type == .toolExecuteAbort,
                      let abort = envelope.decode(ToolExecuteAbortEvent.self) {
                cancelTrackedToolExecutionTask(
                    for: capability,
                    requestID: abort.request_id
                )
            } else if capability == .llm,
                      envelope.type == .conversationToolsSkip,
                      let skip = envelope.decode(ConversationToolsSkipEvent.self),
                      let handler = conversationToolsSkipHandler {
                await handler(skip)
            }
            return
        }

        if case .disconnected = event {
            cancelTrackedToolExecutionTasks(for: capability)
        }
        if case .failure = event {
            cancelTrackedToolExecutionTasks(for: capability)
        }

        await updateState(for: capability) { state in
            switch event {
            case .connected:
                logger.info(
                    "transport_event_connected",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "phase": .string(state.phase.rawValue)
                    ]
                )
                if state.phase != .connected {
                    state.phase = .connecting
                }
                state.failure = nil

            case let .disconnected(disconnection):
                logger.info(
                    "transport_event_disconnected",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "willRetry": .string(disconnection.willRetry.description),
                        "reason": .string(disconnection.reason ?? "nil")
                    ]
                )
                state.phase = disconnection.willRetry ? .connecting : .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: disconnection.reason,
                    occurredAt: .now,
                    appError: disconnection.appError
                )

            case let .failure(failure):
                logger.info(
                    "transport_event_failure",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "message": .string(failure.error.message)
                    ]
                )
                state.phase = .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: failure.error.message,
                    occurredAt: .now,
                    appError: failure.appError ?? AppError.from(realtimePayload: failure.error)
                )
            case .message:
                break
            }
        }

        if case .connected = event, capability == .llm {
            await handleLlmTransportReady()
        }
    }

    internal func emitSyntheticDisconnection(
        capability: Capability,
        reason: String?,
        willRetry: Bool,
        appError: AppError? = nil
    ) async {
        let disconnection = RealtimeSessionDisconnection(
            reason: reason,
            willRetry: willRetry,
            appError: appError
        )
        await handleTransportEvent(
            capability: capability,
            transport: NullTransportConnection.shared,
            event: .disconnected(disconnection)
        )
    }

    internal func emitSyntheticFailure(
        capability: Capability,
        appError: AppError,
        fallbackDetails: [String: String] = [:]
    ) async {
        let payload = appError.realtimePayload(extraDetails: fallbackDetails)
        let failure = RealtimeSessionFailure(error: payload, appError: appError)
        await handleTransportEvent(
            capability: capability,
            transport: NullTransportConnection.shared,
            event: .failure(failure)
        )
    }
}

private actor NullTransportConnection: TransportConnection {
    static let shared = NullTransportConnection()

    let policy = SessionPolicy()

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    func send(_ command: TransportCommand) async throws {
        _ = command
        throw AppError(code: .realtime(.sessionUnavailable))
    }

    func shutdown() async {}
}
