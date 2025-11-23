import Foundation

struct SttCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> SttCapability

    init(make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> SttCapability) {
        self.make = make
    }
}

extension SttCapabilityFactory {
    static let unsupported = Self { snapshot in
        throw CapabilityError(
            code: .capabilityUnavailable,
            message: "No STT capability registered for kind \(snapshot.kind.rawValue)"
        )
    }

    static func whisperLocal(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: WhisperSttCapability.ModelService = .live,
        installables: StorageInstallablesClient
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .whisper else {
                throw CapabilityError(
                    code: .capabilityUnavailable,
                    message: "Whisper capability requires kind .whisper"
                )
            }

            return WhisperSttCapability(
                snapshot: snapshot,
                eventBufferLimit: eventBufferLimit,
                service: service,
                installables: installables
            )
        }
    }

    static func live(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: WhisperSttCapability.ModelService = .live,
        installables: StorageInstallablesClient
    ) -> Self {
        let whisper = Self.whisperLocal(
            eventBufferLimit: eventBufferLimit,
            service: service,
            installables: installables
        )

        return Self { snapshot in
            switch (snapshot.kind, snapshot.connectionType) {
            case (.whisper, .onDevice):
                return try await whisper.make(snapshot)
            default:
                throw CapabilityError(
                    code: .capabilityUnavailable,
                    message: "No STT capability registered for kind \(snapshot.kind.rawValue)"
                )
            }
        }
    }
}
