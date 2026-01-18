import Foundation
import Logging

extension CapabilitySessionRegistry {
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
                    event: event
                )
            }
        }
    }

    internal func stopTransportObserver(for capability: Capability) {
        guard let task = transportMonitorTasks.removeValue(forKey: capability) else { return }
        task.cancel()
        logger.debug(
            "transport_monitor_stopped",
            metadata: ["capability": .string(capability.rawValue)]
        )
    }

    internal func handleTransportEvent(
        capability: Capability,
        event: RealtimeSessionEvent
    ) async {
        if case .message = event {
            return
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
                    appError: nil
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
        willRetry: Bool
    ) async {
        let disconnection = RealtimeSessionDisconnection(reason: reason, willRetry: willRetry)
        await handleTransportEvent(
            capability: capability,
            event: .disconnected(disconnection)
        )
    }

    internal func emitSyntheticFailure(
        capability: Capability,
        message: String,
        details: [String: String] = [:]
    ) async {
        let payload = RealtimeErrorPayload(message: message, details: details)
        let failure = RealtimeSessionFailure(error: payload)
        await handleTransportEvent(
            capability: capability,
            event: .failure(failure)
        )
    }
}
