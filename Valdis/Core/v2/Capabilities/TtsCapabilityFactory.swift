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

    static func appleOnDevice(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: AppleTtsCapability.SpeechService = .live
    ) -> Self {
        Self { descriptor in
            guard descriptor.kind == .apple else {
                throw ProviderError.capabilityUnavailable(
                    "Apple TTS capability requires kind .apple"
                )
            }

            return AppleTtsCapability(
                descriptor: descriptor,
                eventBufferLimit: eventBufferLimit,
                service: service
            )
        }
    }

    static func live(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: AppleTtsCapability.SpeechService = .live
    ) -> Self {
        let apple = Self.appleOnDevice(
            eventBufferLimit: eventBufferLimit,
            service: service
        )

        return Self { descriptor in
            switch (descriptor.kind, descriptor.connectionType) {
            case (.apple, .onDevice):
                return try await apple.make(descriptor)
            default:
                throw ProviderError.capabilityUnavailable(
                    "No TTS capability registered for kind \(descriptor.kind.rawValue)"
                )
            }
        }
    }
}
