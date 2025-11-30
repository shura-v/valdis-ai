import Foundation
import Logging

extension CapabilitySessionRegistry {
    func emitEvent(_ event: CapabilitySessionRegistryEvent) {
        for continuation in observers.values {
            continuation.yield(event)
        }
    }

    func emitModelLifecycleEvent(
        capability: Capability,
        provider: ProviderSnapshot,
        modelID: String,
        action: ModelLifecycleAction,
        status: ModelLifecycleStatus,
        message: String? = nil
    ) {
        let payload = ModelLifecycleEvent(
            capability: capability,
            provider: provider,
            modelID: modelID,
            action: action,
            status: status,
            message: message
        )
        emitEvent(.modelLifecycle(payload))
    }

    func events() -> AsyncStream<CapabilitySessionRegistryEvent> {
        AsyncStream { continuation in
            let id = UUID()
            Task { self.addObserver(id: id, continuation: continuation) }
        }
    }

    func sessionEvents() async -> AsyncStream<SessionEvent> {
        await sessionStateRegistry.observe()
    }

    internal func addObserver(
        id: UUID,
        continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    ) {
        continuation.onTermination = { @Sendable _ in
            Task { await self.removeObserver(id: id) }
        }

        observers[id] = continuation

        for capability in Capability.allCases {
            let provider = selectedProvider(for: capability)
            continuation.yield(.activeProviderChanged(capability: capability, provider: provider))
        }
    }

    internal func removeObserver(id: UUID) {
        observers.removeValue(forKey: id)
    }
}
