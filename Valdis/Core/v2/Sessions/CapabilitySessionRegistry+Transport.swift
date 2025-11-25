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
                if state.phase != .connected {
                    state.phase = .connecting
                }
                state.failure = nil

            case let .disconnected(disconnection):
                state.phase = disconnection.willRetry ? .connecting : .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: disconnection.reason,
                    occurredAt: .now
                )

            case let .failure(failure):
                state.phase = .failed
                state.failure = SessionFailure(
                    reason: .networkLost,
                    message: failure.error.message,
                    occurredAt: .now
                )
            case .message:
                break
            }
        }

        var shouldRehandshake = false
        switch event {
        case .connected:
            if capability == .llm,
               consumePendingRehandshake(for: .llm) {
                shouldRehandshake = true
            }
        case .disconnected:
            if capability == .llm {
                markRehandshakePending(.llm)
            }
        case .failure:
            if capability == .llm {
                markRehandshakePending(.llm)
            }
        case .message:
            break
        }

        if shouldRehandshake {
            await rehandshakeLlmConnection()
        }
    }

    internal func markRehandshakePending(_ capability: Capability) {
        pendingRehandshake[capability] = true
    }

    internal func consumePendingRehandshake(for capability: Capability) -> Bool {
        guard pendingRehandshake[capability] == true else { return false }
        pendingRehandshake.removeValue(forKey: capability)
        return true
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
