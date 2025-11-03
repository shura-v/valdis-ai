@testable import Valdis
import Foundation
import XCTest

final class LlmSessionTests: XCTestCase {
    func testEventsForwardedAndErrorTerminatesStream() async throws {
        let capability = TestLlmCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        await capability.send(.connected)
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)

        let failure = RealtimeErrorPayload(message: "boom")
        await capability.send(.error(failure))

        let second = await iterator.next()
        XCTAssertEqual(second, .error(failure))
        let end = await iterator.next()
        XCTAssertNil(end)
    }

    func testTeardownEmitsCancellationError() async {
        let capability = TestLlmCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .ollama)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let events = await session.events()
        var iterator = events.makeAsyncIterator()

        await session.teardown()

        let event = await iterator.next()
        guard case let .error(errorEvent) = event else {
            XCTFail("Expected error event")
            return
        }

        XCTAssertEqual(errorEvent.message, "Session cancelled")
        XCTAssertEqual(errorEvent.details["providerKind"], descriptor.kind.rawValue)
        XCTAssertEqual(errorEvent.details["connectionType"], descriptor.connectionType.rawValue)
        let terminated = await iterator.next()
        XCTAssertNil(terminated)
    }

    func testCommandsDelegateToCapability() async throws {
        let capability = TestLlmCapability()
        let descriptor = ProviderDescriptor(id: UUID(), kind: .serverBacked)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let listRequest = LlmModelListRequest(requestID: UUID())
        try await session.listModels(listRequest)

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let inference = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: responseID,
            replyToMessageID: messageID,
            items: [ConversationItemsCreateEvent.Item(text: "Hello", id: messageID)],
            prompt: "Hello",
            modelID: "gpt-test"
        )
        try await session.createResponse(inference)

        let cancellation = LlmResponseCancellation(conversationID: inference.conversationID, responseID: inference.responseID)
        try await session.cancelResponse(cancellation)

        let listed = await capability.listModelRequests
        XCTAssertEqual(listed, [listRequest])
        let inferred = await capability.inferenceRequests
        XCTAssertEqual(inferred, [inference])
        let cancelled = await capability.cancellationRequests
        XCTAssertEqual(cancelled, [cancellation])
    }
}

private actor TestLlmCapability: LlmCapability {
    nonisolated let stream: AsyncStream<LlmSessionEvent>
    let continuation: AsyncStream<LlmSessionEvent>.Continuation
    
    private var storedListModelRequests: [LlmModelListRequest] = []
    private var storedInferenceRequests: [LlmInferenceRequest] = []
    private var storedCancellationRequests: [LlmResponseCancellation] = []
    nonisolated let facet: LlmConversationsFacet?

    init(conversationsFacet: LlmConversationsFacet? = nil) {
        let pair = AsyncStream<LlmSessionEvent>.makeStream(bufferingPolicy: .unbounded)
        self.stream = pair.stream
        self.continuation = pair.continuation
        self.facet = conversationsFacet
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { facet }

    func listModels(_ request: LlmModelListRequest) async throws {
        storedListModelRequests.append(request)
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        storedInferenceRequests.append(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        storedCancellationRequests.append(cancellation)
    }

    nonisolated func events() -> AsyncStream<LlmSessionEvent> { stream }
    func send(_ event: LlmSessionEvent) { continuation.yield(event) }
    
    var listModelRequests: [LlmModelListRequest] { get async { storedListModelRequests } }
    var inferenceRequests: [LlmInferenceRequest] { get async { storedInferenceRequests } }
    var cancellationRequests: [LlmResponseCancellation] { get async { storedCancellationRequests } }
}
