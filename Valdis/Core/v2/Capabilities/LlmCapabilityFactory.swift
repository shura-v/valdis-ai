import Foundation

struct LlmCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> LlmCapability

    init(make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> LlmCapability) {
        self.make = make
    }
}

extension LlmCapabilityFactory {
    static let unsupported = Self { snapshot in
        throw ProviderError.capabilityUnavailable(
            "No LLM capability registered for kind \(snapshot.kind.rawValue)"
        )
    }

    static func ollamaHTTP(
        keychain: KeychainClient = .live,
        networkClient: OllamaLlmCapability.NetworkClient = .live(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .ollama else {
                throw ProviderError.capabilityUnavailable(
                    "Ollama HTTP capability requires kind .ollama"
                )
            }

            return OllamaLlmCapability(
                snapshot: snapshot,
                keychain: keychain,
                networkClient: networkClient,
                dateProvider: dateProvider,
                uuidProvider: uuidProvider
            )
        }
    }

    static func live(
        keychain: KeychainClient = .live,
        networkClient: OllamaLlmCapability.NetworkClient = .live(),
        transportFactory: TransportFactory = TransportFactory(),
        policy: SessionPolicy = SessionPolicy(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) -> Self {
        let ollamaHTTPFactory = Self.ollamaHTTP(
            keychain: keychain,
            networkClient: networkClient,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider
        )

        return Self { snapshot in
            switch snapshot.connectionType {
            case .http:
                switch snapshot.kind {
                case .ollama:
                    return try await ollamaHTTPFactory.make(snapshot)
                default:
                    throw ProviderError.capabilityUnavailable(
                        "No HTTP LLM capability registered for kind \(snapshot.kind.rawValue)"
                    )
                }
            case .serverBacked:
                do {
                    let transport = try transportFactory.makeTransport(
                        snapshot: snapshot,
                        connectionType: snapshot.connectionType
                    )
                    return try ServerBackedLlmCapability(
                        snapshot: snapshot,
                        transport: transport,
                        policy: policy,
                        dateProvider: dateProvider,
                        uuidProvider: uuidProvider
                    )
                } catch {
                    throw ProviderError.capabilityUnavailable(
                        "Failed to create server-backed LLM capability for kind \(snapshot.kind.rawValue): \(error)"
                    )
                }
            case .onDevice:
                throw ProviderError.capabilityUnavailable(
                    "No on-device LLM capability registered for kind \(snapshot.kind.rawValue)"
                )
            }
        }
    }
}
