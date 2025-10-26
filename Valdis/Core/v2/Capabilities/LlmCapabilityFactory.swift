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

    static func ollamaHTTP(
        keychain: KeychainClient = .live,
        networkClient: OllamaLlmCapability.NetworkClient = .live(),
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) -> Self {
        Self { descriptor in
            guard descriptor.kind == .ollama else {
                throw ProviderError.capabilityUnavailable(
                    "Ollama HTTP capability requires kind .ollama"
                )
            }

            return OllamaLlmCapability(
                descriptor: descriptor,
                keychain: keychain,
                networkClient: networkClient,
                eventBufferLimit: eventBufferLimit,
                dateProvider: dateProvider,
                uuidProvider: uuidProvider
            )
        }
    }

    static func live(
        keychain: KeychainClient = .live,
        networkClient: OllamaLlmCapability.NetworkClient = .live(),
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) -> Self {
        let ollamaHTTPFactory = Self.ollamaHTTP(
            keychain: keychain,
            networkClient: networkClient,
            eventBufferLimit: eventBufferLimit,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider
        )

        return Self { descriptor in
            switch (descriptor.kind, descriptor.connectionType) {
            case (.ollama, .http):
                return try await ollamaHTTPFactory.make(descriptor)
            default:
                throw ProviderError.capabilityUnavailable(
                    "No LLM capability registered for kind \(descriptor.kind.rawValue)"
                )
            }
        }
    }
}
