@testable import Valdis
import Foundation
import XCTest

final class ChatWorkflowClientTests: XCTestCase {
    func testSubmitCancelsActiveInferenceBeforeStartingNext() async throws {
        let capability = TestCapability()
        let registry = SessionRegistry()
        let factory = LlmCapabilityFactory { _ in capability }
        let policy = SessionPolicy(eventBufferLimit: 4)
        let uuidSequence = LockedValue<[UUID]>([
            UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!
        ])
        let generator = UUIDGenerator {
            uuidSequence.withValue { storage in
                guard storage.isEmpty == false else { return UUID() }
                return storage.removeFirst()
            }
        }

        let client = ChatWorkflowClient.live(
            registry: registry,
            capabilityFactory: factory,
            policy: policy,
            uuid: generator
        )

        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )

        let conversationID = UUID()
        let firstMessage = ProviderResponseCreateEvent.Message(text: "Hello", id: UUID())
        let firstEvent = ProviderResponseCreateEvent(
            conversation_id: conversationID,
            messages: [firstMessage],
            model: "model-a",
            params: nil
        )

        try await client.submit(firstEvent, descriptor)

        let firstRequests = await capability.inferenceRequests
        XCTAssertEqual(firstRequests.count, 1)
        XCTAssertEqual(firstRequests.first?.prompt, "Hello")

        let secondMessage = ProviderResponseCreateEvent.Message(text: "Second", id: UUID())
        let secondEvent = ProviderResponseCreateEvent(
            conversation_id: conversationID,
            messages: [secondMessage],
            model: "model-b",
            params: nil
        )

        let submitTask = Task {
            try await client.submit(secondEvent, descriptor)
        }

        let cancellation = try await capability.awaitCancellation()
        XCTAssertEqual(cancellation.conversationID, conversationID)

        let cancelledResponseID = cancellation.responseID
        await capability.send(
            .responseCancelled(
                ServerBackedLLMResponseCancelledEvent(
                    conversationID: conversationID,
                    responseID: cancelledResponseID,
                    updatedAt: Date()
                )
            )
        )

        try await submitTask.value

        let allRequests = await capability.inferenceRequests
        XCTAssertEqual(allRequests.count, 2)
        XCTAssertEqual(allRequests.last?.prompt, "Second")
    }
}

private final class TestCapability: LlmCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private struct State {
        var inferenceRequests: [LlmInferenceRequest] = []
        var cancellations: [LlmResponseCancellation] = []
        var continuations: [UUID: AsyncStream<LlmSessionEvent>.Continuation] = [:]
    }

    private let state = ManagedCriticalState(State())

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        state.withCriticalRegion { storage in
            storage.inferenceRequests.append(request)
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        state.withCriticalRegion { storage in
            storage.cancellations.append(cancellation)
        }
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let identifier = UUID()

            state.withCriticalRegion { storage in
                storage.continuations[identifier] = continuation
            }

            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id: identifier)
            }
        }
    }

    func awaitCancellation() async throws -> LlmResponseCancellation {
        while true {
            let cancellation = state.withCriticalRegion { storage in
                storage.cancellations.last
            }

            if let cancellation {
                return cancellation
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    var inferenceRequests: [LlmInferenceRequest] {
        get async {
            state.withCriticalRegion { storage in
                storage.inferenceRequests
            }
        }
    }

    func send(_ event: LlmSessionEvent) async {
        let continuations = state.withCriticalRegion { storage in
            Array(storage.continuations.values)
        }

        for continuation in continuations {
            continuation.yield(event)
        }

        await Task.yield()
    }

    private func removeContinuation(id: UUID) {
        state.withCriticalRegion { storage in
            storage.continuations.removeValue(forKey: id)
        }
    }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<T>(_ operation: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation(&value)
    }
}
