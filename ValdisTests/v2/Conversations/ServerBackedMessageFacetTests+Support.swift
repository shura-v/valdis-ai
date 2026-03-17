import Vapor
import XCTest
@testable import Valdis

func makeServerBackedFacetSnapshot(
    id: UUID = UUID(),
    label: String = "Server Provider",
    baseURL: String = "https://example.com"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: .serverBacked,
        label: label,
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "",
        updatedAt: .init(timeIntervalSince1970: 1_700_000_000)
    )
}

func makeServerBackedFacetSessionState(
    provider: ProviderSnapshot
) -> SessionState {
    SessionState(
        capability: .llm,
        provider: provider,
        phase: .connected,
        failure: nil
    )
}

actor ServerBackedFacetRecordingEventEmitter: RealtimeEventEmitting {
    struct MessageRecord: Equatable, Sendable {
        var dto: MessageDTO
        var conversationId: UUID
        var initiating: UUID?
    }

    private var createdMessages: [MessageRecord] = []
    private var stateChanges: [ConversationDTO] = []

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: nil
            )
        )
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {
        createdMessages.append(
            MessageRecord(
                dto: dto,
                conversationId: conversationId,
                initiating: nil
            )
        )
    }

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {
        stateChanges.append(dto)
    }

    func sendConversationDeleted(conversationId _: UUID) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {
        _ = event
    }

    func sendError(
        appError _: AppError,
        ws _: WebSocket?,
        conversationId _: UUID?,
        requestId _: String?,
        fallbackDetails _: [String : String]
    ) async {}

    func createdMessageCount() async -> Int {
        createdMessages.count
    }

    func createdMessageRecords() async -> [MessageRecord] {
        createdMessages
    }

    func stateChangeCount() async -> Int {
        stateChanges.count
    }

    func stateChanges() async -> [ConversationDTO] {
        stateChanges
    }
}

struct ServerBackedFacetNoopEventEmitter: RealtimeEventEmitting {
    func sendMessageIgnored(id: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {}

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId: UUID
    ) async throws {}

    func sendConversationStateChanged(
        _ dto: ConversationDTO
    ) async {}

    func sendConversationDeleted(conversationId: UUID) async {}

    func broadcastToAllConnections(
        _ event: any RealtimeEvent
    ) async {}

    func sendError(
        appError: AppError,
        ws: WebSocket?,
        conversationId _: UUID?,
        requestId _: String?,
        fallbackDetails: [String : String]
    ) async {}
}

actor ServerBackedFacetInferenceSessionsRecorder {
    private var pendingStates: [SessionState]
    private let fallbackState: SessionState?
    private var recordedCommands: [InferenceCommand] = []
    private var recordedResumeCommands: [InferenceResumeCommand] = []

    init(states: [SessionState]) {
        self.pendingStates = states
        self.fallbackState = states.last
    }

    nonisolated func makeClient() -> InferenceSessionsClient {
        let recorder = self
        return InferenceSessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await recorder.nextState()
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
            runInferenceEvents: { command in
                await recorder.record(command: command)
                return recorder.makeCancelledStream(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID
                )
            },
            resumeInferenceEvents: { command in
                await recorder.record(resume: command)
                return recorder.makeCancelledStream(
                    conversationID: command.request.conversationID,
                    responseID: command.request.responseID
                )
            },
            cancelInference: { _ in }
        )
    }

    private func nextState() -> SessionState? {
        if pendingStates.isEmpty {
            return fallbackState
        }
        return pendingStates.removeFirst()
    }

    private func record(command: InferenceCommand) {
        recordedCommands.append(command)
    }

    private func record(resume command: InferenceResumeCommand) {
        recordedResumeCommands.append(command)
    }

    nonisolated func makeCancelledStream(conversationID: UUID, responseID: UUID) -> AsyncStream<InferenceEvent> {
        AsyncStream { continuation in
            continuation.yield(
                .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        updatedAt: Date()
                    )
                )
            )
            continuation.finish()
        }
    }

    var commands: [InferenceCommand] {
        get async { recordedCommands }
    }

    var resumeCommands: [InferenceResumeCommand] {
        get async { recordedResumeCommands }
    }

    func waitForCommands(
        count: Int,
        maxAttempts: Int = 50
    ) async -> [InferenceCommand] {
        var attempts = maxAttempts
        while recordedCommands.count < count && attempts > 0 {
            attempts -= 1
            await Task.yield()
        }
        return recordedCommands
    }

    func waitForResumeCommands(
        count: Int,
        maxAttempts: Int = 50
    ) async -> [InferenceResumeCommand] {
        var attempts = maxAttempts
        while recordedResumeCommands.count < count && attempts > 0 {
            attempts -= 1
            await Task.yield()
        }
        return recordedResumeCommands
    }
}

actor ServerBackedFacetAttachmentDownloadRecorder {
    struct Record: Equatable {
        let providerID: UUID
        let conversationID: UUID
        let attachmentID: UUID
    }

    private var calls: [Record] = []

    nonisolated func makeClient() -> AttachmentDownloadClient {
        let recorder = self
        return AttachmentDownloadClient { provider, conversationID, attachmentID in
            await recorder.append(
                Record(
                    providerID: provider.id,
                    conversationID: conversationID,
                    attachmentID: attachmentID
                )
            )
            return attachmentID
        }
    }

    private func append(_ record: Record) {
        calls.append(record)
    }

    func records() -> [Record] {
        calls
    }
}
