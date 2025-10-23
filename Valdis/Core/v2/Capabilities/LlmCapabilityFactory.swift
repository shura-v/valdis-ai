import Foundation

struct LlmCapabilityFactory: Sendable {
    var make: @Sendable (_ descriptor: ProviderDescriptor) async throws -> LlmCapability

    init(make: @escaping @Sendable (_ descriptor: ProviderDescriptor) async throws -> LlmCapability) {
        self.make = make
    }
}

extension LlmCapabilityFactory {
    static let unsupported = Self { descriptor in
        throw ProviderError.capabilityUnavailable(
            "No LLM capability registered for kind \(descriptor.kind.rawValue)"
        )
    }
}
