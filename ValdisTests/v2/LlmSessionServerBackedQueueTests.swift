@testable import Valdis
import Logging
import XCTest

final class LlmSessionServerBackedQueueTests: XCTestCase {
    func testLifecycleFlushesAfterHydration() async throws {
        let facet = TestConversationsFacet()
        let capability = QueueTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked, connectionType: .serverBacked)
        let policy = SessionPolicy(eventBufferLimit: 4)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock()
        )

        let conversationID = UUID()
        let stepRecorder = StepRecorder()

        await session.enqueueConversationOperation(.create(id: conversationID, title: "First"))
        await session.enqueueConversationOperation(.edit(id: conversationID, title: "Renamed"))
        await session.enqueueConversationOperation(.delete(id: conversationID))

        let result = try await session.performServerBackedLifecycle(
            attach: {
                await stepRecorder.append("attach")
            },
            hydrate: {
                await stepRecorder.append("hydrate")
            }
        )

        let recordedSteps = await stepRecorder.value()
        let recordedOps = await facet.operations()

        XCTAssertEqual(recordedSteps, ["attach", "hydrate"])
        XCTAssertEqual(result, .some(.completed))
        XCTAssertEqual(
            recordedOps,
            [
                .create(id: conversationID, title: "First"),
                .edit(id: conversationID, title: "Renamed"),
                .delete(id: conversationID)
            ]
        )
        let pendingAfter = await session.pendingConversationOperations()
        XCTAssertTrue(pendingAfter.isEmpty)
    }

    func testLifecycleRecomputesQueuesAfterFlush() async throws {
        let facet = TestConversationsFacet()
        let capability = QueueTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked, connectionType: .serverBacked)
        let policy = SessionPolicy(eventBufferLimit: 4)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock()
        )

        await session.enqueueConversationOperation(.create(id: UUID(), title: "One"))
        _ = try await session.performServerBackedLifecycle(attach: {}, hydrate: {})

        let recomputeCalls = await facet.recomputeCalls()
        XCTAssertEqual(recomputeCalls, 1)
    }

    func testQueueIdempotencyAcrossReconnects() async throws {
        let conversationID = UUID()
        let facet = TestConversationsFacet(createFailures: [conversationID: 1])
        let capability = QueueTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked, connectionType: .serverBacked)
        let retry = SessionPolicy.RetryPolicy(step: .zero, maximumDelay: .zero, maximumAttempts: 1)
        let policy = SessionPolicy(retryPolicy: retry)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock()
        )

        await session.enqueueConversationOperation(.create(id: conversationID, title: "One"))
        await session.enqueueConversationOperation(.create(id: conversationID, title: "Duplicate"))
        await session.enqueueConversationOperation(.delete(id: conversationID))

        let initialPending = await session.pendingConversationOperations()
        XCTAssertEqual(
            initialPending,
            [
                .create(id: conversationID, title: "Duplicate"),
                .delete(id: conversationID)
            ]
        )

        let firstResult = try await session.performServerBackedLifecycle(attach: {}, hydrate: {})
        let afterFirstPending = await session.pendingConversationOperations()
        XCTAssertEqual(firstResult, .some(.stalled))
        XCTAssertEqual(
            afterFirstPending,
            [
                .create(id: conversationID, title: "Duplicate"),
                .delete(id: conversationID)
            ]
        )

        let secondResult = try await session.performServerBackedLifecycle(attach: {}, hydrate: {})
        let recordedFacetOps = await facet.operations()
        XCTAssertEqual(secondResult, .some(.completed))
        XCTAssertEqual(
            recordedFacetOps,
            [
                .create(id: conversationID, title: "Duplicate"),
                .delete(id: conversationID)
            ]
        )
        let finalPending = await session.pendingConversationOperations()
        XCTAssertTrue(finalPending.isEmpty)
    }

    func testEditOperationsDeduplicateAndFlush() async throws {
        let firstConversation = UUID()
        let secondConversation = UUID()
        let facet = TestConversationsFacet()
        let capability = QueueTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked, connectionType: .serverBacked)
        let policy = SessionPolicy()
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock()
        )

        await session.enqueueConversationOperation(.edit(id: firstConversation, title: "One"))
        await session.enqueueConversationOperation(.edit(id: firstConversation, title: "Two"))
        await session.enqueueConversationOperation(.edit(id: secondConversation, title: "Alpha"))

        let pendingBefore = await session.pendingConversationOperations()
        XCTAssertEqual(
            pendingBefore,
            [
                .edit(id: firstConversation, title: "Two"),
                .edit(id: secondConversation, title: "Alpha")
            ]
        )

        let result = try await session.performServerBackedLifecycle(attach: {}, hydrate: {})
        XCTAssertEqual(result, .some(.completed))

        let recordedFacetOps = await facet.operations()
        XCTAssertEqual(
            recordedFacetOps,
            [
                .edit(id: firstConversation, title: "Two"),
                .edit(id: secondConversation, title: "Alpha")
            ]
        )
        let pendingAfter = await session.pendingConversationOperations()
        XCTAssertTrue(pendingAfter.isEmpty)
    }

    func testLogsWarningWhenRetriesExhausted() async throws {
        let recorder = LogRecorder()
        let logger = Logger(label: "Sessions.Queue.Tests") { _ in
            TestLogHandler(recorder: recorder)
        }

        let conversationID = UUID()
        let facet = TestConversationsFacet(alwaysFailCreate: [conversationID])
        let capability = QueueTestLlmCapability(conversationsFacet: facet)
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked, connectionType: .serverBacked)
        let retry = SessionPolicy.RetryPolicy(step: .zero, maximumDelay: .zero, maximumAttempts: 2)
        let policy = SessionPolicy(retryPolicy: retry)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy,
            clock: ContinuousClock(),
            logger: logger
        )

        await session.enqueueConversationOperation(.create(id: conversationID, title: nil))

        let result = try await session.performServerBackedLifecycle(attach: {}, hydrate: {})
        XCTAssertEqual(result, .some(.stalled))

        let logs = recorder.snapshot()
        XCTAssertFalse(logs.isEmpty)
        guard let warning = logs.last else {
            return XCTFail("Expected warning log entry")
        }

        XCTAssertEqual(warning.level, .warning)
        XCTAssertEqual(warning.metadata["conversationId"], .string(conversationID.uuidString))
        XCTAssertEqual(warning.metadata["operation"], .string("create"))
    }
}

private actor StepRecorder {
    private var steps: [String] = []

    func append(_ value: String) {
        steps.append(value)
    }

    func value() -> [String] {
        steps
    }
}

private actor TestConversationsFacet: LlmConversationsFacet {
    enum Error: Swift.Error, Equatable {
        case transient
        case rejected
    }

    private var recorded: [ConversationOp] = []
    private var createFailures: [UUID: Int]
    private var editFailures: [UUID: Int]
    private var deleteFailures: [UUID: Int]
    private let alwaysFailCreate: Set<UUID>
    private let alwaysFailEdit: Set<UUID>
    private let alwaysFailDelete: Set<UUID>
    private var recomputeCount = 0

    init(
        createFailures: [UUID: Int] = [:],
        editFailures: [UUID: Int] = [:],
        deleteFailures: [UUID: Int] = [:],
        alwaysFailCreate: Set<UUID> = [],
        alwaysFailEdit: Set<UUID> = [],
        alwaysFailDelete: Set<UUID> = []
    ) {
        self.createFailures = createFailures
        self.editFailures = editFailures
        self.deleteFailures = deleteFailures
        self.alwaysFailCreate = alwaysFailCreate
        self.alwaysFailEdit = alwaysFailEdit
        self.alwaysFailDelete = alwaysFailDelete
    }

    func createConversation(id: UUID, title: String?) async throws {
        if alwaysFailCreate.contains(id) {
            throw Error.rejected
        }
        if let remaining = createFailures[id], remaining > 0 {
            createFailures[id] = remaining - 1
            throw Error.transient
        }
        recorded.append(.create(id: id, title: title))
    }

    func editConversation(id: UUID, title: String?) async throws {
        if alwaysFailEdit.contains(id) {
            throw Error.rejected
        }
        if let remaining = editFailures[id], remaining > 0 {
            editFailures[id] = remaining - 1
            throw Error.transient
        }
        recorded.append(.edit(id: id, title: title))
    }

    func deleteConversation(id: UUID) async throws {
        if alwaysFailDelete.contains(id) {
            throw Error.rejected
        }
        if let remaining = deleteFailures[id], remaining > 0 {
            deleteFailures[id] = remaining - 1
            throw Error.transient
        }
        recorded.append(.delete(id: id))
    }

    func operations() -> [ConversationOp] {
        recorded
    }

    func recomputeActiveQueues() async {
        recomputeCount += 1
    }

    func recomputeCalls() -> Int {
        recomputeCount
    }
}

private actor QueueTestLlmCapability: @preconcurrency LlmCapability {
    private let stream: AsyncStream<LlmSessionEvent>
    private let continuation: AsyncStream<LlmSessionEvent>.Continuation
    private let facet: LlmConversationsFacet

    init(conversationsFacet: LlmConversationsFacet) {
        let pair = AsyncStream<LlmSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        stream = pair.stream
        continuation = pair.continuation
        facet = conversationsFacet
        continuation.finish()
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { facet }

    func listModels(_ request: LlmModelListRequest) async throws {}

    func createResponse(_ request: LlmInferenceRequest) async throws {}

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}

    func events() -> AsyncStream<LlmSessionEvent> {
        stream
    }
}

private final class LogRecorder: @unchecked Sendable {
    private var records: [LogRecord] = []
    private let lock = NSLock()

    func append(_ record: LogRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }

    func snapshot() -> [LogRecord] {
        lock.lock()
        let value = records
        lock.unlock()
        return value
    }
}

private struct LogRecord {
    var level: Logger.Level
    var message: String
    var metadata: Logger.Metadata
}

private struct TestLogHandler: LogHandler {
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace

    private let recorder: LogRecorder

    init(recorder: LogRecorder) {
        self.recorder = recorder
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        var combined = self.metadata
        if let metadata {
            combined.merge(metadata) { _, new in new }
        }

        let record = LogRecord(
            level: level,
            message: String(describing: message),
            metadata: combined
        )
        recorder.append(record)
    }
}
