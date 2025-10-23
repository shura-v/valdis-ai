import Foundation

struct TtsCapabilityFactory: Sendable {
    var make: @Sendable (_ descriptor: ProviderDescriptor) async throws -> TtsCapability

    init(make: @escaping @Sendable (_ descriptor: ProviderDescriptor) async throws -> TtsCapability) {
        self.make = make
    }
}

extension TtsCapabilityFactory {
    static let unsupported = Self { descriptor in
        throw ProviderError.capabilityUnavailable(
            "No TTS capability registered for kind \(descriptor.kind.rawValue)"
        )
    }
}
