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

    static func whisperLocal(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: WhisperSttCapability.ModelService = .live
    ) -> Self {
        Self { descriptor in
            guard descriptor.kind == .whisper else {
                throw ProviderError.capabilityUnavailable(
                    "Whisper capability requires kind .whisper"
                )
            }

            return WhisperSttCapability(
                descriptor: descriptor,
                eventBufferLimit: eventBufferLimit,
                service: service
            )
        }
    }

    static func live(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: WhisperSttCapability.ModelService = .live
    ) -> Self {
        let whisper = Self.whisperLocal(
            eventBufferLimit: eventBufferLimit,
            service: service
        )

        return Self { descriptor in
            switch (descriptor.kind, descriptor.connectionType) {
            case (.whisper, .onDevice):
                return try await whisper.make(descriptor)
            default:
                throw ProviderError.capabilityUnavailable(
                    "No STT capability registered for kind \(descriptor.kind.rawValue)"
                )
            }
        }
    }
}
