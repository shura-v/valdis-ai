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

private actor TestCapability: LlmCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { nil }

    private var inferenceStorage: [LlmInferenceRequest] = []
    private var cancellations: [LlmResponseCancellation] = []
    private var continuations: [UUID: AsyncStream<LlmSessionEvent>.Continuation] = [:]

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        inferenceStorage.append(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        cancellations.append(cancellation)
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let identifier = UUID()
            Task { await register(continuation, id: identifier) }
        }
    }

    func awaitCancellation() async throws -> LlmResponseCancellation {
        while cancellations.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return cancellations.last!
    }

    var inferenceRequests: [LlmInferenceRequest] { get async { inferenceStorage } }

    func send(_ event: LlmSessionEvent) async {
        for continuation in continuations.values {
            continuation.yield(event)
        }
        await Task.yield()
    }

    private func register(
        _ continuation: AsyncStream<LlmSessionEvent>.Continuation,
        id: UUID
    ) {
        continuations[id] = continuation
        continuation.onTermination = { [id] @Sendable _ in
            Task { await self.remove(id: id) }
        }
    }

    private func remove(id: UUID) {
        continuations.removeValue(forKey: id)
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
