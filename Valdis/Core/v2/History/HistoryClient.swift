import Dependencies
import Foundation
import Logging
#if DEBUG
import XCTestDynamicOverlay
#endif

enum HistorySyncStatus: Equatable, Sendable {
    case success
    case skipped
    case failed(HistorySyncError)
}

struct HistoryClient: Sendable {
    var syncConversation: @Sendable (_ conversationID: UUID) async -> HistorySyncStatus
    var state: @Sendable (_ conversationID: UUID) async -> HistoryConversationPipelineState
}

extension HistoryClient {
    static let unimplemented = Self(
        syncConversation: { _ in
#if DEBUG
            XCTFail("HistoryClient.syncConversation is unimplemented")
#endif
            return .skipped
        },
        state: { _ in HistoryConversationPipelineState.initial }
    )

    static let noop = Self(
        syncConversation: { _ in .skipped },
        state: { _ in HistoryConversationPipelineState.initial }
    )

    static func live(
        logger: Logger = Logger(label: "HistoryClient"),
        attachmentBinaryResolver: AttachmentBinaryResolver? = nil,
        attachmentUploadClient: AttachmentUploadClient? = nil,
        attachmentDownloadClient: AttachmentDownloadClient? = nil
    ) -> Self {
        let dependencies = LiveDependencies()
        let resolvedAttachmentBinaryResolver = attachmentBinaryResolver
            ?? .live(storageAttachments: dependencies.storageClient.attachments)
        let resolvedAttachmentUploadClient = attachmentUploadClient
            ?? .live()
        let resolvedAttachmentDownloadClient = attachmentDownloadClient
            ?? .live(storageAttachments: dependencies.storageClient.attachments)
        let actor = HistoryClientActor(
            logger: logger,
            capabilitySessions: dependencies.capabilitySessions,
            historyState: dependencies.historySyncStateClient,
            conversations: dependencies.storageClient.conversations,
            messages: dependencies.messages,
            attachmentBinaryResolver: resolvedAttachmentBinaryResolver,
            attachmentUploadClient: resolvedAttachmentUploadClient,
            attachmentDownloadClient: resolvedAttachmentDownloadClient,
            sessionPolicy: dependencies.sessionPolicy,
            uuid: dependencies.uuid
        )
        return Self(
            syncConversation: { conversationID in
                await actor.syncConversation(conversationID)
            },
            state: { conversationID in
                await actor.state(for: conversationID)
            }
        )
    }
}

private enum HistoryClientKey: DependencyKey {
    static var liveValue: HistoryClient { .live() }
    static let testValue: HistoryClient = .noop
    static let previewValue: HistoryClient = .live()
}

extension DependencyValues {
    var history: HistoryClient {
        get { self[HistoryClientKey.self] }
        set { self[HistoryClientKey.self] = newValue }
    }
}

private struct LiveDependencies {
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.historySyncStateClient) var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.storageClient) var storageClient: StorageClient
    @Dependency(\.messages) var messages: MessagesClient
    @Dependency(\.sessionPolicy) var sessionPolicy: SessionPolicy
    @Dependency(\.uuid) var uuid: IdGenerator
}

actor HistoryClientActor {
    struct ProviderFingerprint: Equatable {
        var providerID: UUID
        var baseURL: String

        init(snapshot: ProviderSnapshot) {
            providerID = snapshot.id
            baseURL = Self.normalize(snapshot.baseURL)
        }

        private static func normalize(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while value.hasSuffix("/") {
                value.removeLast()
            }
            return value
        }
    }

    enum SyncError: Swift.Error, Equatable, Sendable {
        case connectionUnavailable
        case requestFailed(message: String, details: [String: String])
        case unexpectedAcknowledgement
    }

    let logger: Logger
    let capabilitySessions: CapabilitySessionsClient
    let historyState: any HistorySyncStateClientType
    let conversations: StorageConversationsClient
    let messages: MessagesClient
    let attachmentBinaryResolver: AttachmentBinaryResolver
    let attachmentUploadClient: AttachmentUploadClient
    let attachmentDownloadClient: AttachmentDownloadClient
    let sessionPolicy: SessionPolicy
    let uuid: IdGenerator
    var inflightSyncTasks: [UUID: Task<HistorySyncResponseEvent, Swift.Error>] = [:]
    var lastProviderSnapshot: ProviderSnapshot?
    var lastProviderFingerprint: ProviderFingerprint?
    var latestSessionState: SessionState?
    var conversationStates: [UUID: ConversationPipelineState] = [:]
    var observationTask: Task<Void, Never>? = nil
    var isHistorySessionConnected = false
    var hasObservedSessionState = false
    var hasObservationStreamCompleted = false
    var activeTransport: (any TransportConnection)?

    init(
        logger: Logger,
        capabilitySessions: CapabilitySessionsClient,
        historyState: any HistorySyncStateClientType,
        conversations: StorageConversationsClient,
        messages: MessagesClient,
        attachmentBinaryResolver: AttachmentBinaryResolver,
        attachmentUploadClient: AttachmentUploadClient,
        attachmentDownloadClient: AttachmentDownloadClient,
        sessionPolicy: SessionPolicy,
        uuid: IdGenerator
    ) {
        self.logger = logger
        self.capabilitySessions = capabilitySessions
        self.historyState = historyState
        self.conversations = conversations
        self.messages = messages
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentUploadClient = attachmentUploadClient
        self.attachmentDownloadClient = attachmentDownloadClient
        self.sessionPolicy = sessionPolicy
        self.uuid = uuid
    }

    deinit {
        observationTask?.cancel()
    }

    func syncConversation(_ conversationID: UUID) async -> HistorySyncStatus {
        guard Task.isCancelled == false else { return .skipped }

        startObservationIfNeeded()

        let metadata = baseMetadata(conversationID: conversationID)
        logger.debug("history_sync_requested", metadata: metadata)

        guard let state = await resolveActiveHistoryState(conversationID: conversationID) else {
            await setConversationPhase(conversationID, .waitingForSession)
            return .skipped
        }

        await ensureFingerprint(for: state.provider, conversationID: conversationID)

        await setConversationPhase(conversationID, .syncing)

        final class SyncStatusBox: @unchecked Sendable {
            var value: HistorySyncStatus
            init(_ value: HistorySyncStatus) { self.value = value }
        }

        let statusBox = SyncStatusBox(.skipped)
        let transportResolution = await waitForHistoryTransport(
            conversationID: conversationID,
            provider: state.provider
        )

        switch transportResolution {
        case let .ready(transport):
            statusBox.value = await self.performSync(
                conversationID: conversationID,
                provider: state.provider,
                transport: transport
            )
        case .noop:
            logger.debug(
                "history_sync_skipped_session_noop",
                metadata: providerMetadata(conversationID: conversationID, provider: state.provider)
            )
            statusBox.value = .skipped
        case .pending:
            logger.error(
                "history_sync_missing_transport",
                metadata: providerMetadata(conversationID: conversationID, provider: state.provider)
            )
            statusBox.value = .failed(HistorySyncError(message: "Connection unavailable"))
        case .skipped:
            logger.debug(
                "history_sync_skipped_transport_cancelled",
                metadata: providerMetadata(conversationID: conversationID, provider: state.provider)
            )
            statusBox.value = .skipped
        }

        let status = statusBox.value
        await finalizeSync(conversationID: conversationID, status: status)
        return status
    }

}
extension HistoryClientActor {
    struct ConversationPipelineState {
        enum Phase {
            case idle
            case waitingForSession
            case syncing
            case failed(HistorySyncError)
        }

        var phase: Phase = .idle
        var hasCompletedInitialSync = false
    }

}

extension HistoryClientActor.ConversationPipelineState.Phase {
    var asPublicPhase: HistoryConversationPipelineState.Phase {
        switch self {
        case .idle:
            return .idle
        case .waitingForSession:
            return .waitingForSession
        case .syncing:
            return .syncing
        case let .failed(error):
            return .failed(error)
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = components
        let seconds = Double(components.seconds)
        let attoseconds = Double(components.attoseconds)
        return seconds + attoseconds / 1_000_000_000_000_000_000
    }
}
