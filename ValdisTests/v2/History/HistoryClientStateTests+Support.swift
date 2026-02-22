import Dependencies
import Logging
import XCTest
@testable import Valdis

actor SessionStateHolder {
    private var state: SessionState?

    func set(_ newState: SessionState?) {
        state = newState
    }

    func get() -> SessionState? {
        state
    }
}

actor HistoryTransportRecorder {
    private var itemEvents: [ConversationItemsCreateEvent] = []
    private var responseEvents: [ConversationResponseCreateEvent] = []
    private var historyRequests: [HistorySyncRequestEvent] = []
    private var attachmentPreflightRequests: [AttachmentSyncPreflightRequestEvent] = []

    func record(_ command: TransportCommand) {
        guard case let .realtime(envelope) = command.payload else { return }
        if let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            attachmentPreflightRequests.append(request)
        } else if let request = envelope.decode(HistorySyncRequestEvent.self) {
            historyRequests.append(request)
        } else if let items = envelope.decode(ConversationItemsCreateEvent.self) {
            itemEvents.append(items)
        } else if let response = envelope.decode(ConversationResponseCreateEvent.self) {
            responseEvents.append(response)
        }
    }

    func items() -> [ConversationItemsCreateEvent] {
        itemEvents
    }

    func responses() -> [ConversationResponseCreateEvent] {
        responseEvents
    }

    func historySyncRequests() -> [HistorySyncRequestEvent] {
        historyRequests
    }

    func recordedAttachmentPreflightRequests() -> [AttachmentSyncPreflightRequestEvent] {
        attachmentPreflightRequests
    }
}

actor TestTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder

    init(policy: SessionPolicy = SessionPolicy(), recorder: HistoryTransportRecorder) {
        self.policy = policy
        self.recorder = recorder
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor HistorySyncTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let preflightUploadIDs: [UUID]
    private let preflightDownloadIDs: [UUID]

    init(
        policy: SessionPolicy = SessionPolicy(),
        recorder: HistoryTransportRecorder,
        preflightUploadIDs: [UUID] = [],
        preflightDownloadIDs: [UUID] = []
    ) {
        self.policy = policy
        self.recorder = recorder
        self.preflightUploadIDs = preflightUploadIDs
        self.preflightDownloadIDs = preflightDownloadIDs
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard
            case let .realtime(envelope) = command.payload
        else {
            return
        }

        if envelope.type == .attachmentSyncPreflightRequest,
           let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self) {
            let response = AttachmentSyncPreflightResponseEvent(
                request_id: request.request_id,
                conversation_id: request.conversation_id,
                upload_attachment_ids: preflightUploadIDs,
                download_attachment_ids: preflightDownloadIDs
            )
            let responseEnvelope = try RealtimeEventEnvelope(response)
            eventContinuation.yield(.message(responseEnvelope))
            return
        }

        guard envelope.type == .historySyncRequest,
              let request = envelope.decode(HistorySyncRequestEvent.self) else {
            return
        }

        let response = HistorySyncResponseEvent(
            request_id: request.request_id,
            conversation_id: request.conversation_id,
            cursor: request.cursor,
            messages: []
        )
        let responseEnvelope = try RealtimeEventEnvelope(response)
        eventContinuation.yield(.message(responseEnvelope))
        eventContinuation.finish()
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor PreflightFailureTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy
    private let recorder: HistoryTransportRecorder
    private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation
    private let errorMessage: String

    init(
        policy: SessionPolicy = SessionPolicy(),
        recorder: HistoryTransportRecorder,
        errorMessage: String
    ) {
        self.policy = policy
        self.recorder = recorder
        self.errorMessage = errorMessage
        let stream = AsyncStream<RealtimeSessionEvent>.makeStream()
        self.eventStream = stream.stream
        self.eventContinuation = stream.continuation
    }

    func send(_ command: TransportCommand) async throws {
        await recorder.record(command)
        guard
            case let .realtime(envelope) = command.payload,
            envelope.type == .attachmentSyncPreflightRequest,
            let request = envelope.decode(AttachmentSyncPreflightRequestEvent.self)
        else {
            return
        }

        let payload = RealtimeErrorPayload(
            message: errorMessage,
            details: ["request_id": request.request_id.uuidString.lowercased()]
        )
        let errorEvent = ErrorEvent(error: payload)
        let responseEnvelope = try RealtimeEventEnvelope(errorEvent)
        eventContinuation.yield(.message(responseEnvelope))
        eventContinuation.finish()
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    nonisolated func cancel(id _: TransportCancellation) {}

    nonisolated func shutdown() async {}
}

actor UploadedAttachmentRecorder {
    private var records: [(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID)] = []

    func record(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID) {
        records.append((
            providerKind: providerKind,
            conversationID: conversationID,
            attachmentID: attachmentID
        ))
    }

    func uploadedAttachmentIDs() -> [UUID] {
        records.map(\.attachmentID)
    }

    func uploadConversationIDs() -> [UUID] {
        records.map(\.conversationID)
    }
}

actor DownloadedAttachmentRecorder {
    private var records: [(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID)] = []

    func record(providerKind: ProviderKind, conversationID: UUID, attachmentID: UUID) {
        records.append((
            providerKind: providerKind,
            conversationID: conversationID,
            attachmentID: attachmentID
        ))
    }

    func downloadedAttachmentIDs() -> [UUID] {
        records.map(\.attachmentID)
    }

    func downloadConversationIDs() -> [UUID] {
        records.map(\.conversationID)
    }
}

actor HistorySessionHolder {
    private var session: HistorySession?

    func set(_ newValue: HistorySession?) {
        session = newValue
    }

    func get() -> HistorySession? {
        session
    }
}
