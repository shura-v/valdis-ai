import XCTest
@testable import Valdis

final class LlmResponseEventStreamBuilderTests: XCTestCase {
    func testProviderStepResultsBridgeIntoInferenceEvents() async {
        let conversationID = UUID()
        let responseID = UUID()
        let toolCallID = UUID()
        let now = Date(timeIntervalSince1970: 1_234)
        let builder = LlmResponseEventStreamBuilder(
            dateProvider: { now },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! },
            nextSequence: { _ in 7 },
            providerStepProvider: { _, _ in
                AsyncStream { continuation in
                    continuation.yield(.textDelta("Hel"))
                    continuation.yield(
                        .toolCall(
                            .init(
                                toolCallID: toolCallID,
                                toolName: NearbyPlacesTool.name,
                                phase: .started,
                                detail: "Resolving"
                            )
                        )
                    )
                    continuation.yield(.completed(.init(text: "Hello")))
                    continuation.finish()
                }
            },
            errorPayloadProvider: { _ in
                RealtimeErrorPayload(message: "unexpected")
            }
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: UUID(),
            modelID: "test-model",
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                history: [PromptChunk(role: .user, content: "Hi")]
            )
        )
        let promptEnvelope = request.promptEnvelope!

        let events = builder.streamResponseEvents(
            request: request,
            promptEnvelope: promptEnvelope
        )

        var collected: [InferenceEvent] = []
        for await event in events {
            collected.append(event)
        }

        XCTAssertEqual(collected.count, 3)

        guard case let .textDelta(payload) = collected[0] else {
            return XCTFail("Expected textDelta event")
        }
        XCTAssertEqual(payload.text, "Hel")
        XCTAssertEqual(payload.conversationID, conversationID)
        XCTAssertEqual(payload.responseID, responseID)

        guard case let .toolCall(payload) = collected[1] else {
            return XCTFail("Expected toolCall event")
        }
        XCTAssertEqual(payload.toolCallID, toolCallID)
        XCTAssertEqual(payload.toolName, NearbyPlacesTool.name)
        XCTAssertEqual(payload.phase, .started)
        XCTAssertEqual(payload.detail, "Resolving")

        guard case let .completed(message, completion) = collected[2] else {
            return XCTFail("Expected completed event")
        }
        XCTAssertEqual(message.conversationID, conversationID)
        XCTAssertEqual(message.seq, 7)
        XCTAssertEqual(message.text, "Hello")
        XCTAssertEqual(completion.responseID, responseID)
    }

    func testCollectTerminalResultTreatsToolCallAsIncompleteStream() async {
        let conversationID = UUID()
        let responseID = UUID()
        let toolCallID = UUID()

        let events = AsyncStream<InferenceEvent> { continuation in
            continuation.yield(
                .toolCall(
                    InferenceToolCallEvent(
                        conversationID: conversationID,
                        responseID: responseID,
                        toolCallID: toolCallID,
                        toolName: NearbyPlacesTool.name,
                        phase: .started,
                        detail: nil,
                        updatedAt: Date(timeIntervalSince1970: 1_234)
                    )
                )
            )
            continuation.finish()
        }

        let result = await LlmResponseResult.collect(from: events)
        XCTAssertNil(result)
    }
}
