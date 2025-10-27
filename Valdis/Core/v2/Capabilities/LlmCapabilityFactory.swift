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
        transportFactory: TransportFactory = TransportFactory(),
        codec: ServerBackedCodec = ServerBackedCodec(),
        policy: SessionPolicy = SessionPolicy(),
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        legacyProviderFactory: @escaping @Sendable (ProviderDescriptor) throws -> any LLMProvider = ProviderFactory.makeLLM
    ) -> Self {
        let ollamaHTTPFactory = Self.ollamaHTTP(
            keychain: keychain,
            networkClient: networkClient,
            eventBufferLimit: eventBufferLimit,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider
        )
        let legacyFactory = Self.legacyBridged(
            providerFactory: legacyProviderFactory,
            eventBufferLimit: eventBufferLimit,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider
        )

        return Self { descriptor in
            switch descriptor.connectionType {
            case .http:
                switch descriptor.kind {
                case .ollama:
                    return try await ollamaHTTPFactory.make(descriptor)
                default:
                    throw ProviderError.capabilityUnavailable(
                        "No HTTP LLM capability registered for kind \(descriptor.kind.rawValue)"
                    )
                }
            case .serverBacked:
                do {
                    let transport = try transportFactory.makeTransport(
                        storageKind: descriptor.storageKind,
                        connectionType: descriptor.connectionType
                    )
                    let restConnection: (any RestConnection)?
                    if let candidate = try? transportFactory.makeTransport(
                        storageKind: descriptor.storageKind,
                        connectionType: .http
                    ), let rest = candidate as? any RestConnection {
                        restConnection = rest
                    } else {
                        restConnection = nil
                    }
                    return try ServerBackedLlmCapability(
                        descriptor: descriptor,
                        transport: transport,
                        restConnection: restConnection,
                        codec: codec,
                        policy: policy,
                        keychain: keychain,
                        dateProvider: dateProvider,
                        uuidProvider: uuidProvider
                    )
                } catch {
                    throw ProviderError.capabilityUnavailable(
                        "Failed to create server-backed LLM capability for kind \(descriptor.kind.rawValue): \(error)"
                    )
                }
            case .onDevice:
                throw ProviderError.capabilityUnavailable(
                    "No on-device LLM capability registered for kind \(descriptor.kind.rawValue)"
                )
            }
        }
    }

    /// Produces a capability backed by the legacy `LLMProvider` stack so the
    /// new session pipeline can reuse existing integrations until native
    /// v2 capabilities ship for those descriptors.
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
