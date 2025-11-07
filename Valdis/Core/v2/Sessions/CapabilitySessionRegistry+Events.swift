import Foundation

extension CapabilitySessionRegistry {
    func emitEvent(_ event: CapabilitySessionRegistryEvent) {
        for continuation in observers.values {
            continuation.yield(event)
        }
    }
}
