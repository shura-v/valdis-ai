import Foundation
import Logging
import XCTestDynamicOverlay

enum CapabilitySessionRegistryError: Error, Equatable {
    case capabilityNotConfigured(Capability)
}

enum CapabilitySessionRegistryEvent: Equatable, Sendable {
    case activeProviderChanged(capability: Capability, provider: ProviderSnapshot?)
    case willDisconnect(
        capability: Capability,
        provider: ProviderSnapshot,
        reason: SessionDisconnectReason
    )
    case modelLifecycle(ModelLifecycleEvent)
}

struct ModelLifecycleEvent: Equatable, Sendable {
    var capability: Capability
    var provider: ProviderSnapshot
    var modelID: String
    var action: ModelLifecycleAction
    var status: ModelLifecycleStatus
    var message: String?
}

enum ModelLifecycleAction: String, Equatable, Sendable {
    case unload
}

enum ModelLifecycleStatus: String, Equatable, Sendable {
    case started
    case succeeded
    case failed
}

struct CapabilitySessionRegistryClient: Sendable {
    var events: @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>
    var sessionEvents: @Sendable () async -> AsyncStream<SessionEvent>
    var currentSelection: @Sendable (_ capability: Capability) async -> RoleSelectionRecord?

    init(
        events: @escaping @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>,
        sessionEvents: @escaping @Sendable () async -> AsyncStream<SessionEvent>,
        currentSelection: @escaping @Sendable (_ capability: Capability) async -> RoleSelectionRecord? = { _ in nil }
    ) {
        self.events = events
        self.sessionEvents = sessionEvents
        self.currentSelection = currentSelection
    }
}

extension CapabilitySessionRegistryClient {
    static let unimplemented = Self(
        events: {
            XCTFail("CapabilitySessionRegistryClient.events is unimplemented")
            return AsyncStream<CapabilitySessionRegistryEvent> { continuation in
                continuation.finish()
            }
        },
        sessionEvents: {
            XCTFail("CapabilitySessionRegistryClient.sessionEvents is unimplemented")
            return AsyncStream<SessionEvent> { continuation in
                continuation.finish()
            }
        },
        currentSelection: { capability in
            XCTFail("CapabilitySessionRegistryClient.currentSelection(\(capability)) is unimplemented")
            return nil
        }
    )

    static func live(registry: CapabilitySessionRegistry) -> Self {
        Self(
            events: {
                await registry.events()
            },
            sessionEvents: {
                await registry.sessionEvents()
            },
            currentSelection: { capability in
                await registry.currentSelectionRecord(for: capability)
            }
        )
    }
}

actor CapabilitySessionRegistry {
    struct ConnectionEntry<Session: Sendable>: Sendable {
        let id: UUID
        var snapshot: ProviderSnapshot
        var sessionTask: Task<Session, Error>
        var session: Session?
    }

    let llmFactory: LlmCapabilityFactory
    let sttFactory: SttCapabilityFactory
    let ttsFactory: TtsCapabilityFactory
    let policy: SessionPolicy
    let logger: Logger
    let keychain: KeychainClient
    let providerInstances: StorageProviderInstancesClient
    let storageSelections: StorageSelectionClient
    let ttsVoiceCacheInvalidator: @Sendable () async -> Void
    var toolExecuteRequestHandler: (@Sendable (ToolExecuteRequestEvent, any TransportConnection) async -> Void)?
    var conversationToolsSkipHandler: (@Sendable (ConversationToolsSkipEvent) async -> Void)?

    var selectedLlmProvider: ProviderSnapshot?
    var selectedSttProvider: ProviderSnapshot?
    var selectedTtsProvider: ProviderSnapshot?
    var selectionRecords: [Capability: RoleSelectionRecord?] = [:]
    var providerInventories: [Capability: [ProviderSnapshot]] = [:]
    var observers: [UUID: AsyncStream<CapabilitySessionRegistryEvent>.Continuation] = [:]
    let sessionStateRegistry: CapabilitySessionStateRegistry
    var llmConnection: ConnectionEntry<LlmSession>?
    var sttConnection: ConnectionEntry<SttSession>?
    var ttsConnection: ConnectionEntry<TtsSession>?
    var transportMonitorTasks: [Capability: Task<Void, Never>] = [:]
    var transportToolExecutionTasks: [Capability: [UUID: Task<Void, Never>]] = [:]
    var transportToolExecutionTaskIDsByRequestID: [Capability: [UUID: UUID]] = [:]
    var transportAbortedToolRequestIDs: [Capability: Set<UUID>] = [:]
    var ensureSessionTasks: [Capability: Task<Void, Error>] = [:]
    var ensureSessionSelections: [Capability: ProviderSnapshot?] = [:]
    var periodicProbeTasks: [Capability: Task<Void, Never>] = [:]
    var selectionObservationTasks: [Capability: Task<Void, Never>] = [:]
    var providerObservationTasks: [Capability: Task<Void, Never>] = [:]
    var selectionObserverReady: Set<Capability> = []
    var providerObserverReady: Set<Capability> = []
    var bootstrapContinuations: [CheckedContinuation<Void, Never>] = []

    init(
        sessionRegistry: CapabilitySessionStateRegistry = CapabilitySessionStateRegistry(),
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy,
        keychain: KeychainClient = .live,
        providerInstances: StorageProviderInstancesClient = .noop,
        storageSelections: StorageSelectionClient = .noop,
        logger: Logger = Logger(label: "CapabilitySessions"),
        toolExecuteRequestHandler: (@Sendable (ToolExecuteRequestEvent, any TransportConnection) async -> Void)? = nil,
        conversationToolsSkipHandler: (@Sendable (ConversationToolsSkipEvent) async -> Void)? = nil,
        ttsVoiceCacheInvalidator: @escaping @Sendable () async -> Void = {
            AppleTTSVoiceCatalog.shared.invalidate()
        }
    ) {
        self.llmFactory = llmFactory
        self.sttFactory = sttFactory
        self.ttsFactory = ttsFactory
        self.policy = policy
        self.sessionStateRegistry = sessionRegistry
        self.logger = logger
        self.keychain = keychain
        self.storageSelections = storageSelections
        self.providerInstances = providerInstances
        self.toolExecuteRequestHandler = toolExecuteRequestHandler
        self.conversationToolsSkipHandler = conversationToolsSkipHandler
        self.ttsVoiceCacheInvalidator = ttsVoiceCacheInvalidator
    }

    func currentSelectionRecord(for capability: Capability) -> RoleSelectionRecord? {
        selectionRecords[capability] ?? nil
    }

}
