import Foundation

struct SttCapabilityFactory: Sendable {
    var make: @Sendable (_ descriptor: ProviderDescriptor) async throws -> SttCapability

    init(make: @escaping @Sendable (_ descriptor: ProviderDescriptor) async throws -> SttCapability) {
        self.make = make
    }
}

extension SttCapabilityFactory {
    static let unsupported = Self { descriptor in
        throw ProviderError.capabilityUnavailable(
            "No STT capability registered for kind \(descriptor.kind.rawValue)"
        )
    }
}
