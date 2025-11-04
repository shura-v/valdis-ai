import Dependencies
import XCTestDynamicOverlay

private enum CapabilitySessionRegistryClientKey: DependencyKey {
    static let liveValue = CapabilitySessionRegistryClient.unimplemented
    static let testValue = CapabilitySessionRegistryClient.unimplemented
    static let previewValue = CapabilitySessionRegistryClient.unimplemented
}

extension DependencyValues {
    var legacyCapabilitySessions: CapabilitySessionRegistryClient {
        get { self[CapabilitySessionRegistryClientKey.self] }
        set { self[CapabilitySessionRegistryClientKey.self] = newValue }
    }
}
