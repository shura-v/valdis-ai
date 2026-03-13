import Foundation

struct LlmCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> (capability: LlmCapability, transport: (any TransportConnection)?)

    init(
        make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> (capability: LlmCapability, transport: (any TransportConnection)?)
    ) {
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
        storageAttachments: StorageAttachmentsClient = .unimplemented,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .ollama else {
                throw ProviderError.capabilityUnavailable(
                    "Ollama HTTP capability requires kind .ollama"
                )
            }
            guard snapshot.baseURL.nonEmpty != nil else {
                throw ProviderError.capabilityUnavailable("Ollama base URL is missing (not configured)")
            }

            let capability = OllamaLlmCapability(
                snapshot: snapshot,
                keychain: keychain,
                networkClient: networkClient,
                dateProvider: dateProvider,
                uuidProvider: uuidProvider,
                storageAttachments: storageAttachments,
                attachmentBinaryResolver: attachmentBinaryResolver,
                attachmentPayloadEncoders: attachmentPayloadEncoders
            )
            return (capability, nil)
        }
    }

    static func live(
        keychain: KeychainClient = .live,
        networkClient: OllamaLlmCapability.NetworkClient = .live(),
        storageAttachments: StorageAttachmentsClient = .unimplemented,
        conversations: ConversationsClient,
        transportFactory: TransportFactory = TransportFactory(),
        policy: SessionPolicy = SessionPolicy(),
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        toolExecutor: ToolExecutorClient = .live(),
        appleLanguageResolver: @escaping @Sendable () async -> String = { "en" },
        runtimeStore: ConversationRuntimeStore = ConversationRuntimeStore(),
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults
    ) -> Self {
        let ollamaHTTPFactory = Self.ollamaHTTP(
            keychain: keychain,
            networkClient: networkClient,
            storageAttachments: storageAttachments,
            dateProvider: dateProvider,
            uuidProvider: uuidProvider,
            attachmentBinaryResolver: attachmentBinaryResolver,
            attachmentPayloadEncoders: attachmentPayloadEncoders
        )

        return Self { snapshot in
            switch snapshot.connectionType {
            case .http:
                switch snapshot.kind {
                case .ollama:
                    return try await ollamaHTTPFactory.make(snapshot)
                case .openAICompatible:
                    let capability = OpenAICompatibleLlmCapability(
                        snapshot: snapshot,
                        keychain: keychain,
                        dateProvider: dateProvider,
                        uuidProvider: uuidProvider,
                        attachmentBinaryResolver: attachmentBinaryResolver,
                        attachmentPayloadEncoders: attachmentPayloadEncoders
                    )
                    return (capability, nil)
                case .anthropic:
                    let capability = AnthropicLlmCapability(
                        snapshot: snapshot,
                        keychain: keychain,
                        dateProvider: dateProvider,
                        uuidProvider: uuidProvider,
                        attachmentBinaryResolver: attachmentBinaryResolver,
                        attachmentPayloadEncoders: attachmentPayloadEncoders
                    )
                    return (capability, nil)
                default:
                    throw ProviderError.capabilityUnavailable(
                        "No HTTP LLM capability registered for kind \(snapshot.kind.rawValue)"
                    )
                }
            case .serverBacked:
                do {
                    let rawTransport = try transportFactory.makeTransport(
                        snapshot: snapshot,
                        connectionType: snapshot.connectionType
                    )
                    let transport = BroadcastingTransportConnection(base: rawTransport)
                    let capability = try ServerBackedLlmCapability(
                        snapshot: snapshot,
                        transport: transport,
                        conversationsClient: conversations,
                        policy: policy,
                        dateProvider: dateProvider,
                        uuidProvider: uuidProvider
                    )
                    return (capability, transport)
                } catch {
                    throw ProviderError.capabilityUnavailable(
                        "Failed to create server-backed LLM capability for kind \(snapshot.kind.rawValue): \(error)"
                    )
                }
            case .onDevice:
                switch snapshot.kind {
                case .apple:
                    if #available(iOS 26, macOS 26, *) {
                        let capability = AppleFoundationLlmCapability(
                            snapshot: snapshot,
                            languageResolver: appleLanguageResolver,
                            dateProvider: dateProvider,
                            uuidProvider: uuidProvider,
                            runtimeStore: runtimeStore,
                            toolExecutor: toolExecutor,
                            attachmentBinaryResolver: attachmentBinaryResolver,
                            attachmentPayloadEncoders: attachmentPayloadEncoders
                        )
                        return (capability, nil)
                    }
                    throw ProviderError.capabilityUnavailable(
                        "Apple Foundation Models require iOS/macOS 26 or newer"
                    )
                default:
                    throw ProviderError.capabilityUnavailable(
                        "No on-device LLM capability registered for kind \(snapshot.kind.rawValue)"
                    )
                }
            }
        }
    }
}
