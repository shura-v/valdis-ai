import Foundation

extension CapabilitySessionRegistry {
    func _testAwaitBootstrap() async {
        await bootstrapReady()
    }

    internal func bootstrapReady() async {
        if selectionObserverReady.count == Capability.allCases.count &&
            providerObserverReady.count == Capability.allCases.count {
            return
        }
        await withCheckedContinuation { continuation in
            bootstrapContinuations.append(continuation)
        }
    }

    internal func markSelectionObserverReady(_ capability: Capability) {
        selectionObserverReady.insert(capability)
        notifyBootstrapContinuationsIfNeeded()
    }

    internal func markProviderObserverReady(_ capability: Capability) {
        providerObserverReady.insert(capability)
        notifyBootstrapContinuationsIfNeeded()
    }

    internal func notifyBootstrapContinuationsIfNeeded() {
        guard selectionObserverReady.count == Capability.allCases.count,
              providerObserverReady.count == Capability.allCases.count else { return }
        let waiters = bootstrapContinuations
        bootstrapContinuations.removeAll()
        for continuation in waiters {
            continuation.resume()
        }
    }
}
