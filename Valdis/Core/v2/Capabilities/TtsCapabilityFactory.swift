import Foundation

struct TtsCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> TtsCapability

    init(make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> TtsCapability) {
        self.make = make
    }
}

extension TtsCapabilityFactory {
    static let unsupported = Self { snapshot in
        throw CapabilityError(
            code: .capabilityUnavailable,
            message:
            "No TTS capability registered for kind \(snapshot.kind.rawValue)"
        )
    }

    static func appleOnDevice(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: AppleTtsCapability.SpeechService = .live
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .apple else {
                throw CapabilityError(
                    code: .capabilityUnavailable,
                    message:
                    "Apple TTS capability requires kind .apple"
                )
            }

            return AppleTtsCapability(
                snapshot: snapshot,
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

        return Self { snapshot in
            switch (snapshot.kind, snapshot.connectionType) {
            case (.apple, .onDevice):
                return try await apple.make(snapshot)
            default:
                throw CapabilityError(
                    code: .capabilityUnavailable,
                    message:
                    "No TTS capability registered for kind \(snapshot.kind.rawValue)"
                )
            }
        }
    }
}
