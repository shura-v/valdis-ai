import Foundation

extension RealtimeRoutes {
    internal func observeCapabilityRegistryEvents() async {
        let stream = await capabilitySessionRegistry.events()
        for await event in stream {
            guard Task.isCancelled == false else { break }
            await handleCapabilityRegistryEvent(event)
        }
    }

    internal func handleCapabilityRegistryEvent(_ event: CapabilitySessionRegistryEvent) async {
        guard case let .modelLifecycle(payload) = event else { return }
        await broadcastModelLifecycle(payload)
    }

    internal func broadcastModelLifecycle(_ payload: ModelLifecycleEvent) async {
        guard
            let action = ProviderModelLifecycleAction(payload.action),
            let status = ProviderModelLifecycleStatus(payload.status)
        else { return }

        let event = ProviderModelLifecycleEvent(
            capability: payload.capability,
            provider_id: payload.provider.id,
            provider_kind: payload.provider.kind,
            model_id: payload.modelID,
            action: action,
            status: status,
            message: payload.message
        )

        await eventEmitter.broadcastToAllConnections(event)
    }
}
