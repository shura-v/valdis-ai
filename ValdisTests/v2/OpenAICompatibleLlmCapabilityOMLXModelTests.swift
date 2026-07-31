@testable import Valdis
import XCTest

final class OpenAICompatibleLlmCapabilityOMLXModelTests: XCTestCase {
    func testChatModelIDsExcludeNonChatOMLXModels() throws {
        let data = Data(
            """
            {
              "models": [
                { "id": "qwen", "model_type": "llm" },
                { "id": "qwen-vl", "model_type": "vlm" },
                { "id": "bge", "model_type": "embedding" },
                { "id": "bge-reranker", "model_type": "reranker" },
                { "id": "whisper", "model_type": "audio_stt" }
              ]
            }
            """.utf8
        )
        let status = try JSONDecoder().decode(OMLXModelsStatusResponse.self, from: data)

        XCTAssertEqual(
            OpenAICompatibleLlmCapability.chatModelIDs(from: status),
            ["qwen", "qwen-vl"]
        )
    }
}
