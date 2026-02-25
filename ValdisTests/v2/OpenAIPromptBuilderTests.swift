import Foundation
import OpenAI
import XCTest
@testable import Valdis

final class OpenAIPromptBuilderTests: XCTestCase {
    func testUserMessagesUseContentPartsOnlyWhenChunkHasResolvedImages() throws {
        let builder = OpenAIPromptBuilder()
        let imageAttachmentID = UUID()
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            history: [
                PromptChunk(role: .user, content: "  text-only  "),
                PromptChunk(role: .user, content: "with-image", attachmentIDs: [imageAttachmentID])
            ]
        )

        let messages = builder.makeMessages(
            envelope: envelope,
            imageDataURLsByAttachmentID: [imageAttachmentID: "data:image/png;base64,ZmFrZQ=="]
        )

        XCTAssertEqual(messages.count, 2)
        XCTAssertTrue(try messageContentIsString(messages[0]))
        XCTAssertTrue(try messageContentIsArray(messages[1]))
    }

    private func messageContentIsString(_ message: ChatQuery.ChatCompletionMessageParam) throws -> Bool {
        let encoded = try JSONEncoder().encode(message)
        let object = try JSONSerialization.jsonObject(with: encoded)
        guard
            let payload = object as? [String: Any],
            let content = payload["content"]
        else {
            XCTFail("Expected content field")
            return false
        }
        return content is String
    }

    private func messageContentIsArray(_ message: ChatQuery.ChatCompletionMessageParam) throws -> Bool {
        let encoded = try JSONEncoder().encode(message)
        let object = try JSONSerialization.jsonObject(with: encoded)
        guard
            let payload = object as? [String: Any],
            let content = payload["content"]
        else {
            XCTFail("Expected content field")
            return false
        }
        return content is [Any]
    }
}
