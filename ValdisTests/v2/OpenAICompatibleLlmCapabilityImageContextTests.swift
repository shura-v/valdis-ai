import XCTest
@testable import Valdis

final class OpenAICompatibleLlmCapabilityImageContextTests: XCTestCase {
    func testHistoryImageAttachmentIDsUsesUserTailOnlyAndCapsAtTen() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )

        let staleA = UUID()
        let staleB = UUID()
        let tailIDs = (0..<12).map { _ in UUID() }
        let history: [PromptChunk] = [
            PromptChunk(role: .user, content: "old", attachmentIDs: [staleA, staleB]),
            PromptChunk(role: .assistant, content: "reply"),
            PromptChunk(role: .user, content: "u1", attachmentIDs: Array(tailIDs.prefix(5))),
            PromptChunk(role: .user, content: "u2", attachmentIDs: Array(tailIDs.suffix(7)))
        ]

        let ids = await capability.historyImageAttachmentIDs(history)

        XCTAssertEqual(ids, Array(tailIDs.suffix(10)))
        XCTAssertFalse(ids.contains(staleA))
        XCTAssertFalse(ids.contains(staleB))
    }
}
