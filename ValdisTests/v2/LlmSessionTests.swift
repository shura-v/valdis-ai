@testable import Valdis
import Foundation
import XCTest

final class LlmSessionTests: XCTestCase {
    func testCommandsDelegateToCapability() async throws {
        let capability = TestLlmCapability()
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-backed",
            baseURL: ""
        )
        let session = LlmSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 8)
        )

        let listRequest = LlmModelListRequest(requestID: UUID())
        _ = try await session.listModels(listRequest)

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
        _ = try await session.createResponse(inference)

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
    private var storedListModelRequests: [LlmModelListRequest] = []
    private var storedInferenceRequests: [LlmInferenceRequest] = []
    private var storedCancellationRequests: [LlmResponseCancellation] = []
    nonisolated let facet: LlmConversationsFacet?

    init(conversationsFacet: LlmConversationsFacet? = nil) {
        self.facet = conversationsFacet
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { facet }

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        storedListModelRequests.append(request)
        return []
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        storedInferenceRequests.append(request)
        return .completed(
            message: ConversationItemAddedEvent(
                conversation_id: request.conversationID,
                message: MessageDTO(
                    id: UUID(),
                    conversation_id: request.conversationID,
                    seq: 0,
                    role: .assistant,
                    text: "",
                    created_at: Date(),
                    updated_at: Date()
                )
            ),
            completion: ConversationResponseCompletedEvent(
                conversation_id: request.conversationID,
                response_id: request.responseID,
                updated_at: Date()
            )
        )
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        storedCancellationRequests.append(cancellation)
    }
    
    var listModelRequests: [LlmModelListRequest] { get async { storedListModelRequests } }
    var inferenceRequests: [LlmInferenceRequest] { get async { storedInferenceRequests } }
    var cancellationRequests: [LlmResponseCancellation] { get async { storedCancellationRequests } }
}
