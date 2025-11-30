import XCTest
@testable import Valdis

final class OllamaPromptBuilderTests: XCTestCase {
    func testBuildsMessagesFromEnvelope() {
        let builder = OllamaPromptBuilder(historyLimit: 4)
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Hi"),
                PromptChunk(role: .assistant, content: "Hello there")
            ]
        )

        let messages = builder.makeMessages(envelope: envelope)
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[0].role, .system)
        XCTAssertEqual(messages[0].content, "GLOBAL_PROMPT")
        XCTAssertEqual(messages[1].role, .user)
        XCTAssertEqual(messages[1].content, "Hi")
        XCTAssertEqual(messages[2].role, .assistant)
        XCTAssertEqual(messages[2].content, "Hello there")
    }

    func testFallbackAppliesContextLimitFromParams() {
        let builder = OllamaPromptBuilder(historyLimit: 8)
        let conversationID = UUID()
        let history = (0..<5).map { index in
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: index,
                isDeleted: false,
                role: index % 2 == 0 ? .user : .assistant,
                text: "Message \(index)",
                createdAt: Date(),
                updatedAt: Date()
            )
        }

        let messages = builder.makeMessages(
            history: history,
            params: LLMParams(maxContextMessages: 2)
        )

        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.first?.content, "Message 3")
        XCTAssertEqual(messages.last?.content, "Message 4")
    }
}
