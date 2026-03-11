import XCTest
import OpenAI
@testable import Valdis

final class OpenAICompatibleLlmCapabilityImageContextTests: XCTestCase {
    func testMakeChatQueryIncludesEnabledToolsWhenModelSupportsThem() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "gpt-4o-mini",
            tools: [
                ToolDefinitionDTO(
                    id: "location",
                    name: "location",
                    display_name: "Location",
                    description: "Returns the user's current location.",
                    input_schema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                        "additionalProperties": .bool(false)
                    ]),
                    enabled: true
                ),
                ToolDefinitionDTO(
                    id: "disabled-location",
                    name: "location_disabled",
                    display_name: "Location Disabled",
                    description: "Should not be sent.",
                    input_schema: .object([
                        "type": .string("object")
                    ]),
                    enabled: false
                )
            ]
        )
        let messages: [ChatQuery.ChatCompletionMessageParam] = [
            .user(.init(content: .string("Hello")))
        ]

        let query = await capability.makeChatQuery(
            kind: "openai",
            request: request,
            supportSnapshot: .init(tools: .supported),
            messages: messages,
            maxOutputTokens: 128,
            temperature: 0.2
        )

        XCTAssertEqual(query.tools?.count, 1)
        XCTAssertEqual(query.tools?.first?.function.name, "location")
    }

    func testMakeChatQueryOmitsToolsWhenNoEnabledToolsRemain() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "gpt-4o-mini",
            tools: [
                ToolDefinitionDTO(
                    id: "location",
                    name: "location",
                    display_name: "Location",
                    description: "Returns the user's current location.",
                    input_schema: .object([
                        "type": .string("object")
                    ]),
                    enabled: false
                )
            ]
        )
        let messages: [ChatQuery.ChatCompletionMessageParam] = [
            .user(.init(content: .string("Hello")))
        ]

        let query = await capability.makeChatQuery(
            kind: "openai",
            request: request,
            supportSnapshot: .init(tools: .supported),
            messages: messages,
            maxOutputTokens: 128,
            temperature: 0.2
        )

        XCTAssertNil(query.tools)
    }

    func testMakeChatQueryOmitsToolsWhenModelExplicitlyDoesNotSupportThem() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "gpt-4o-mini",
            tools: [
                ToolDefinitionDTO(
                    id: "location",
                    name: "location",
                    display_name: "Location",
                    description: "Returns the user's current location.",
                    input_schema: .object([
                        "type": .string("object")
                    ]),
                    enabled: true
                )
            ]
        )
        let messages: [ChatQuery.ChatCompletionMessageParam] = [
            .user(.init(content: .string("Hello")))
        ]

        let query = await capability.makeChatQuery(
            kind: "openai",
            request: request,
            supportSnapshot: .init(tools: .unsupported),
            messages: messages,
            maxOutputTokens: 128,
            temperature: 0.2
        )

        XCTAssertNil(query.tools)
    }

    func testLMStudioModelsDecodeSupportsStringArchitecture() throws {
        let json = """
        {
          "models": [
            {
              "type": "llm",
              "key": "qwen/qwen3-vl-30b",
              "display_name": "Qwen3 VL 30B",
              "architecture": "qwen3_vl_moe",
              "capabilities": {
                "vision": true
              }
            }
          ]
        }
        """
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let decoded = try decoder.decode(OpenAIModelListResponse.self, from: data)

        XCTAssertEqual(decoded.all.count, 1)
        XCTAssertEqual(decoded.all.first?.key, "qwen/qwen3-vl-30b")
        XCTAssertEqual(decoded.all.first?.capabilities?.vision, true)
        XCTAssertEqual(decoded.all.first?.capabilities?.trainedForToolUse, false)
    }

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

    func testModelSupportSnapshotForLMStudioUsesVisionAndToolFlags() async {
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
        let model = OpenAIModel(
            key: "gemma-3-270m-it-qat",
            displayName: "Gemma",
            capabilities: .init(vision: false, trainedForToolUse: true)
        )

        let support = await capability.modelSupportSnapshotForLMStudio(model: model)

        XCTAssertEqual(support.text, .supported)
        XCTAssertEqual(support.image, .unsupported)
        XCTAssertEqual(support.tools, .supported)
    }

    func testModelSupportSnapshotForLMStudioWithoutCapabilitiesFallsBackToUnknown() async {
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
        let model = OpenAIModel(
            key: "gemma-3-270m-it-qat",
            displayName: "Gemma"
        )

        let support = await capability.modelSupportSnapshotForLMStudio(model: model)

        XCTAssertEqual(support, .unknown)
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

    func testEffectiveBaseURLAppendsV1WhenPathDoesNotEndWithV1ForLMStudio() async {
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

        XCTAssertEqual(baseURL, "http://localhost:1234/v1/custom/v1")
    }

    func testEffectiveBaseURLKeepsExistingV1PathForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/custom/v1",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/custom/v1")
    }

    func testEffectiveBaseURLKeepsLegacyRootV1ForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/v1",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/v1")
    }

    func testEffectiveBaseURLNormalizesLegacyRootV1WithTrailingSlashForLMStudio() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/v1/",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let baseURL = await capability.effectiveBaseURL(for: "lmstudio")

        XCTAssertEqual(baseURL, "http://localhost:1234/v1")
    }

    func testModelsURLUsesLMStudioNativeEndpoint() async throws {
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

        let url = try await capability.modelsURL(kind: "lmstudio")

        XCTAssertEqual(url.absoluteString, "http://localhost:1234/v1/custom/api/v1/models")
    }

    func testModelsURLUsesNativeEndpointForLegacyRootV1BaseURL() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/v1",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let url = try await capability.modelsURL(kind: "lmstudio")

        XCTAssertEqual(url.absoluteString, "http://localhost:1234/api/v1/models")
    }

    func testModelsURLUsesNativeEndpointForLegacyRootV1BaseURLWithTrailingSlash() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234/v1/",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let url = try await capability.modelsURL(kind: "lmstudio")

        XCTAssertEqual(url.absoluteString, "http://localhost:1234/api/v1/models")
    }

    func testLMStudioModelsRequestAddsAuthorizationHeaderWhenBearerConfigured() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "LM Studio",
                baseURL: "http://localhost:1234",
                authKind: .bearer,
                credentials: "token-123",
                params: .init(openAICompatibleKind: "lmstudio")
            )
        )

        let request = try await capability.makeLMStudioModelsRequest()

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-123")
    }
}

private func decodeJSONValue(_ schema: JSONSchema) throws -> JSONValue {
    let data = try JSONEncoder().encode(schema)
    return try JSONValue(data: data, decoder: JSONDecoder())
}
