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

    /// Produces a capability backed by the legacy `LLMProvider` stack so the
    /// new session pipeline can reuse existing HTTP integrations until native
    /// v2 capabilities ship.
    static func legacyBridged(
        providerFactory: @escaping @Sendable (ProviderDescriptor) throws -> any LLMProvider = ProviderFactory.makeLLM,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) -> Self {
        Self { descriptor in
            do {
                let provider = try providerFactory(descriptor)
                return LegacyLlmCapabilityAdapter(
                    descriptor: descriptor,
                    provider: provider,
                    eventBufferLimit: eventBufferLimit,
                    dateProvider: dateProvider,
                    uuidProvider: uuidProvider
                )
            } catch {
                throw ProviderError.capabilityUnavailable(
                    "Failed to create legacy LLM provider for kind \(descriptor.kind.rawValue): \(error)"
                )
            }
        }
    }
}
