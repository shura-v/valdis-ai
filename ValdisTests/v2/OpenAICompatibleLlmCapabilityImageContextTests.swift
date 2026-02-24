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

    func testModelSupportSnapshotMarksVisionModalitiesAsSupported() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let model = OpenAIModel(
            id: "openrouter/vision",
            name: nil,
            model: nil,
            architecture: .init(inputModalities: ["text", "image"])
        )

        let support = await capability.modelSupportSnapshot(for: model)

        XCTAssertEqual(support.text, .supported)
        XCTAssertEqual(support.image, .supported)
    }

    func testModelSupportSnapshotMarksTextOnlyAsUnsupported() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let model = OpenAIModel(
            id: "openrouter/text",
            name: nil,
            model: nil,
            architecture: .init(inputModalities: ["text"])
        )

        let support = await capability.modelSupportSnapshot(for: model)

        XCTAssertEqual(support.text, .supported)
        XCTAssertEqual(support.image, .unsupported)
    }

    func testModelSupportSnapshotMarksNoTextAsUnsupported() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let model = OpenAIModel(
            id: "openrouter/image-only",
            name: nil,
            model: nil,
            architecture: .init(inputModalities: ["image"])
        )

        let support = await capability.modelSupportSnapshot(for: model)

        XCTAssertEqual(support.text, .unsupported)
        XCTAssertEqual(support.image, .supported)
    }

    func testEffectiveBaseURLAppendsV1ForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/v1")
    }

    func testEffectiveBaseURLPreservesV1PrefixedPathForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/v1/custom",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/v1/custom")
    }

    func testEffectiveBaseURLPreservesNonV1CustomPathForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/custom",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/custom")
    }
}
