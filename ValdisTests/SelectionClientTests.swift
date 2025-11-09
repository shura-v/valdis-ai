import Logging
import XCTest
@testable import Valdis

final class SelectionClientTests: XCTestCase {
    func testInitialSelectionForwardedPerCapability() async throws {
        let harness = SelectionClientTestHarness()
        let stream = await harness.client.stream()
        let events = SelectionEventStream(stream: stream)

        let record = try await expectNextEvent(for: .llm, events: events)
        let currentRecord = await harness.currentRecord(for: .llm)
        XCTAssertEqual(record, currentRecord)

        let entries = await harness.recorder.entries
        let llmEntries = entries.filter { $0.hasPrefix("update:llm:") }
        XCTAssertEqual(llmEntries.count, 1)
        XCTAssertTrue(llmEntries.first?.contains(currentRecord?.instanceId.uuidString ?? "nil") ?? false)
    }

    func testRepeatedSelectionWritesEmitEvents() async throws {
        let harness = SelectionClientTestHarness()
        let stream = await harness.client.stream()
        let events = SelectionEventStream(stream: stream)

        _ = try await expectNextEvent(for: .llm, events: events)

        let nextRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: UUID(),
            resourceID: "resource-next",
            paramsJSON: Data(),
            updatedAt: Date(timeIntervalSince1970: 50)
        )
        await harness.update(record: nextRecord)

        let eventRecord = try await expectNextEvent(for: .llm, events: events)
        XCTAssertEqual(eventRecord, nextRecord)

        let entries = await harness.recorder.entries
        let llmEntries = entries.filter { $0.hasPrefix("update:llm:") }
        XCTAssertEqual(llmEntries.count, 2)
        XCTAssertTrue(llmEntries.last?.contains(nextRecord.instanceId.uuidString) ?? false)
    }

    func testRegistryFailureSurfacesAfterEvent() async throws {
        let harness = SelectionClientTestHarness()

        let stream = await harness.client.stream()
        let events = SelectionEventStream(stream: stream)

        _ = try await expectNextEvent(for: .llm, events: events)

        let failingRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: UUID(),
            resourceID: "resource-fail",
            paramsJSON: Data(),
            updatedAt: Date(timeIntervalSince1970: 60)
        )
        await harness.recorder.failOnInstanceId(failingRecord.instanceId)
        await harness.update(record: failingRecord)

        let eventRecord = try await expectNextEvent(for: .llm, events: events)
        XCTAssertEqual(eventRecord, failingRecord)

        do {
            _ = try await events.next(timeout: .seconds(15))
            XCTFail("Expected stream to throw after registry failure")
        } catch CapabilitySessionsRecorder.RecorderError.forced {
            // Expected
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }
}

private func expectNextEvent(
    for capability: Capability,
    events: SelectionEventStream,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> RoleSelectionRecord? {
    while let event = try await events.next(timeout: .seconds(5)) {
        if case let .selectionApplied(eventCapability, record) = event,
           eventCapability == capability {
            return record
        }
    }
    XCTFail("Expected event for capability \(capability)", file: file, line: line)
    throw XCTestExpectationError.missingEvent
}

private enum XCTestExpectationError: Error {
    case missingEvent
}

private enum SelectionTestError: Error {
    case timeout
}

private final class SelectionClientTestHarness {
    let recorder = CapabilitySessionsRecorder()
    let client: SelectionClient

    private let storage: SelectionStorage

    init() {
        let initialRecord = RoleSelectionRecord(
            capability: .llm,
            instanceId: UUID(),
            resourceID: "resource",
            paramsJSON: Data(),
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        storage = SelectionStorage(
            initialRecords: Dictionary(uniqueKeysWithValues: Capability.allCases.map { capability in
                if capability == .llm {
                    return (capability, initialRecord)
                }
                return (capability, nil)
            })
        )

        let capabilitySessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
            updateCapabilitySelection: { [recorder] capability, record in
                try await recorder.recordUpdate(capability: capability, record: record)
            },
            reset: { _ in }
        )

        let storageClient = StorageSelectionClient(
            apply: { _ in },
            snapshot: { [storage] capability in
                await storage.snapshot(capability: capability)
            },
            observe: { [storage] capability, replay in
                await storage.observe(capability: capability, replay: replay)
            }
        )

        client = SelectionClient.live(
            storageSelections: storageClient,
            capabilitySessions: capabilitySessions,
            logger: Logger(label: "Test.SelectionClient")
        )
    }

    func currentRecord(for capability: Capability) async -> RoleSelectionRecord? {
        await storage.snapshot(capability: capability)
    }

    func update(record: RoleSelectionRecord, capability: Capability = .llm) async {
        await storage.update(record: record, capability: capability)
    }
}

final class SelectionEventStream: @unchecked Sendable {
    private let recorder: StreamRecorder<SelectionClientEvent>
    private let task: Task<Void, Never>

    init(stream: AsyncThrowingStream<SelectionClientEvent, Error>) {
        let recorder = StreamRecorder<SelectionClientEvent>()
        self.recorder = recorder
        self.task = Task {
            do {
                var iterator = stream.makeAsyncIterator()
                while let event = try await iterator.next() {
                    await recorder.yield(event)
                }
                await recorder.finish()
            } catch {
                await recorder.finish(error: error)
            }
        }
    }

    deinit {
        task.cancel()
    }

    func next(timeout: Duration = .seconds(5)) async throws -> SelectionClientEvent? {
        try await recorder.next(timeout: timeout)
    }
}

actor StreamRecorder<Event: Sendable> {
    private struct Waiter {
        let continuation: CheckedContinuation<Event?, Error>
        let timeoutTask: Task<Void, Never>
    }

    private var buffer: [Event] = []
    private var waiters: [UUID: Waiter] = [:]
    private var isFinished = false
    private var terminalError: Error?

    func yield(_ event: Event) {
        if let (id, waiter) = waiters.first {
            waiters[id] = nil
            waiter.timeoutTask.cancel()
            waiter.continuation.resume(returning: event)
            return
        }
        buffer.append(event)
    }

    func finish(error: Error? = nil) {
        guard isFinished == false else { return }
        isFinished = true
        terminalError = error
        let pending = waiters.values
        waiters = [:]
        for waiter in pending {
            waiter.timeoutTask.cancel()
            if let error {
                waiter.continuation.resume(throwing: error)
            } else {
                waiter.continuation.resume(returning: nil)
            }
        }
    }

    func next(timeout: Duration) async throws -> Event? {
        if buffer.isEmpty == false {
            return buffer.removeFirst()
        }
        if let error = terminalError {
            throw error
        }
        if isFinished {
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            let token = UUID()
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.expireWaiter(token: token)
            }
            waiters[token] = Waiter(continuation: continuation, timeoutTask: timeoutTask)
        }
    }

    private func expireWaiter(token: UUID) {
        guard let waiter = waiters[token] else { return }
        waiters[token] = nil
        waiter.timeoutTask.cancel()
        waiter.continuation.resume(throwing: SelectionTestError.timeout)
    }
}

private actor SelectionStorage {
    private var records: [Capability: RoleSelectionRecord?]
    private var observers: [Capability: [UUID: AsyncStream<RoleSelectionRecord?>.Continuation]] = [:]

    init(initialRecords: [Capability: RoleSelectionRecord?]) {
        records = initialRecords
    }

    func snapshot(capability: Capability) -> RoleSelectionRecord? {
        records[capability] ?? nil
    }

    func observe(capability: Capability, replay: Bool) -> AsyncStream<RoleSelectionRecord?> {
        AsyncStream { continuation in
            let token = UUID()
            var capabilityObservers = observers[capability] ?? [:]
            capabilityObservers[token] = continuation
            observers[capability] = capabilityObservers

            if replay {
                continuation.yield(records[capability] ?? nil)
            }

            continuation.onTermination = { _ in
                Task {
                    await self.removeObserver(capability: capability, token: token)
                }
            }
        }
    }

    func update(record: RoleSelectionRecord?, capability: Capability) {
        records[capability] = record
        guard let capabilityObservers = observers[capability] else { return }
        for continuation in capabilityObservers.values {
            continuation.yield(record)
        }
    }

    private func removeObserver(capability: Capability, token: UUID) {
        guard var capabilityObservers = observers[capability] else { return }
        capabilityObservers[token] = nil
        observers[capability] = capabilityObservers.isEmpty ? nil : capabilityObservers
    }
}

actor CapabilitySessionsRecorder {
    enum RecorderError: Error {
        case forced
    }

    private(set) var entries: [String] = []
    private var failingInstanceId: UUID?

    func recordUpdate(capability: Capability, record: RoleSelectionRecord?) async throws {
        let entry = "update:\(capability.rawValue):\(record?.instanceId.uuidString ?? "nil")"
        entries.append(entry)
        if let failingInstanceId,
           record?.instanceId == failingInstanceId {
            throw RecorderError.forced
        }
    }
    
    func failOnInstanceId(_ id: UUID) {
        failingInstanceId = id
    }
}
