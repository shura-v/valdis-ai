import AnyLanguageModel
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
    static let unsupported = Self { _ in
        throw AppError(code: .provider(.capabilityUnavailable))
    }

    static func live(
        keychain: KeychainClient = .live,
        httpTransport: any HTTPTransport = makeDefaultTransport(),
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
        Self { snapshot in
            switch snapshot.connectionType {
            case .http:
                guard snapshot.capability == .llm, snapshot.kind == .http else {
                    throw AppError(code: .provider(.capabilityUnavailable))
                }
                guard let apiType = snapshot.apiType else {
                    throw AppError(code: .provider(.misconfigured), details: AppErrorDetails(["invalid_field": "apiType"]))
                }
                let configuration = try HttpLlmCapability.Configuration(
                    apiType: apiType, baseURL: snapshot.baseURL, keychainRef: snapshot.keychainRef
                )
                let capability = HttpLlmCapability(
                    configuration: configuration, keychain: keychain, transport: httpTransport,
                    runtimeStore: runtimeStore, attachmentBinaryResolver: attachmentBinaryResolver
                )
                return (capability, nil)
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
                    throw AppError.llmCapabilityUnavailable(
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
                    throw AppError(code: .provider(.appleIntelligenceUnsupportedPlatform))
                default:
                    throw AppError(code: .provider(.capabilityUnavailable))
                }
            }
        }
    }
}
