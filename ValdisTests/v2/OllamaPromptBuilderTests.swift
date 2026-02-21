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

    func testBuildsAttachmentOnlyUserMessageWhenImagesPresent() {
        let builder = OllamaPromptBuilder(historyLimit: 4)
        let attachmentID = UUID()
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [
                PromptChunk(role: .user, content: "   ", attachmentIDs: [attachmentID])
            ]
        )

        let messages = builder.makeMessages(
            envelope: envelope,
            imageBase64ByAttachmentID: [attachmentID: "ZmFrZQ=="]
        )

        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].role, .user)
        XCTAssertEqual(messages[0].content, "")
        XCTAssertEqual(messages[0].images, ["ZmFrZQ=="])
    }
}
