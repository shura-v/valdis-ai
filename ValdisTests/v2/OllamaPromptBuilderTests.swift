import XCTest
@testable import Valdis

final class OllamaPromptBuilderTests: XCTestCase {
    func testBuildsMessagesFromHistory() {
        let builder = OllamaPromptBuilder(historyLimit: 4)
        let conversationID = UUID()
        let now = Date()
        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: " Hi ",
                createdAt: now,
                updatedAt: now
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "Hello there",
                createdAt: now,
                updatedAt: now
            )
        ]

        let messages = builder.makeMessages(history: history, params: nil)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.first?.role, .user)
        XCTAssertEqual(messages.first?.content, "Hi")
        XCTAssertEqual(messages.last?.role, .assistant)
        XCTAssertEqual(messages.last?.content, "Hello there")
    }

    func testAppliesContextLimitFromParams() {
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
