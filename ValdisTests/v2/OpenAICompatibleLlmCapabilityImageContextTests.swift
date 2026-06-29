import XCTest
import OpenAI
import Logging
@testable import Valdis

final class OpenAICompatibleLlmCapabilityImageContextTests: XCTestCase {
    func testToolResultMessageBuildsToolAppendBackPayload() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )

        let message = try await capability.toolResultMessage(
            for: ProviderToolCallPayload(
                id: "call_123",
                toolName: NearbyPlacesTool.name,
                arguments: .object([:])
            ),
            result: ToolExecutionResult(
                toolCallID: UUID(),
                toolName: NearbyPlacesTool.name,
                output: .object(["city": .string("Moscow")])
            )
        )

        guard case let .tool(payload) = message else {
            return XCTFail("Expected tool append-back message")
        }
        XCTAssertEqual(payload.toolCallId, "call_123")
        guard case let .textContent(content) = payload.content else {
            return XCTFail("Expected text tool payload")
        }
        XCTAssertEqual(content, "{\"city\":\"Moscow\"}")
    }

    func testToolCallsParsesIncomingResponsePayload() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let result = try JSONDecoder().decode(ChatResult.self, from: Data("""
        {
          "id": "chatcmpl-1",
          "object": "chat.completion",
          "created": 1730000000,
          "model": "gpt-4o-mini",
          "choices": [
            {
              "index": 0,
              "finish_reason": "tool_calls",
              "message": {
                "role": "assistant",
                "content": null,
                "tool_calls": [
                  {
                    "id": "call_123",
                    "type": "function",
                    "function": {
                      "name": "\(NearbyPlacesTool.name)",
                      "arguments": "{\\\"city\\\":\\\"Moscow\\\",\\\"radius\\\":5}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """.utf8))

        let toolCalls = try await capability.toolCalls(from: result)

        XCTAssertEqual(toolCalls, [
            ProviderToolCallPayload(
                id: "call_123",
                toolName: NearbyPlacesTool.name,
                arguments: .object([
                    "city": .string("Moscow"),
                    "radius": .number(5)
                ])
            )
        ])
    }

    func testProviderStepResultsMapToolCallsToToolLoopFailureInsteadOfEmptyContent() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            ),
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )
        let result = try JSONDecoder().decode(ChatResult.self, from: Data("""
        {
          "id": "chatcmpl-1",
          "object": "chat.completion",
          "created": 1730000000,
          "model": "gpt-4o-mini",
          "choices": [
            {
              "index": 0,
              "finish_reason": "tool_calls",
              "message": {
                "role": "assistant",
                "content": null,
                "tool_calls": [
                  {
                    "id": "call_123",
                    "type": "function",
                    "function": {
                      "name": "\(NearbyPlacesTool.name)",
                      "arguments": "{\\\"city\\\":\\\"Moscow\\\"}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """.utf8))

        let events = try await capability.providerStepResults(
            from: result,
            request: LlmInferenceRequest(
                conversationID: UUID(),
                responseID: UUID(),
                requestID: UUID(),
                replyToMessageID: nil,
                modelID: "gpt-4o-mini"
            ),
            errorDetails: ["providerKind": "open_ai_compatible"],
            logger: Logger(label: "Tests.OpenAICompatible")
        )

        var collected: [LlmResponseEventStreamBuilder.ProviderStepResult] = []
        for await event in events {
            collected.append(event)
        }

        XCTAssertEqual(collected.count, 2)
        guard case let .toolCall(payload) = collected[0] else {
            return XCTFail("Expected toolCall event")
        }
        XCTAssertEqual(payload.toolCallID, UUID(uuidString: "00000000-0000-0000-0000-000000000042"))
        XCTAssertEqual(payload.toolName, NearbyPlacesTool.name)

        guard case let .failed(payload) = collected[1] else {
            return XCTFail("Expected failed event")
        }
        XCTAssertEqual(payload.details["app_error_code"], AppErrorCode.inference(.toolLoopRequired).stableCode)
    }

    func testProviderStepResultsThrowsWhenOnlyReasoningContentReturns() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "http://localhost"
            )
        )
        let result = try JSONDecoder().decode(ChatResult.self, from: Data("""
        {
          "id": "chatcmpl-1",
          "object": "chat.completion",
          "created": 1730000000,
          "model": "local-model",
          "choices": [
            {
              "index": 0,
              "finish_reason": "stop",
              "message": {
                "role": "assistant",
                "content": "",
                "reasoning_content": "Thinking Process:\\n\\nAnswer text"
              }
            }
          ]
        }
        """.utf8))

        do {
            _ = try await capability.providerStepResults(
                from: result,
                request: LlmInferenceRequest(
                    conversationID: UUID(),
                    responseID: UUID(),
                    requestID: UUID(),
                    replyToMessageID: nil,
                    modelID: "local-model"
                ),
                errorDetails: ["providerKind": "open_ai_compatible"],
                logger: Logger(label: "Tests.OpenAICompatible")
            )
            XCTFail("Expected reasoning-only response to throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.thinkingWithoutFinalAnswer))
            XCTAssertEqual(error.details?.entries["provider_error"], "thinking_without_final_answer")
            XCTAssertEqual(error.details?.entries["provider_has_reasoning"], "true")
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }
    }

    func testProviderDefaultsResponseTimeoutUsesLongTimeoutForLocalProviders() {
        XCTAssertEqual(ProviderDefaults.LLM.responseTimeout(providerKind: .ollama), 600)
        XCTAssertEqual(
            ProviderDefaults.LLM.responseTimeout(
                providerKind: .openAICompatible,
                openAICompatibleKind: "openai-compatible"
            ),
            600
        )
        XCTAssertEqual(
            ProviderDefaults.LLM.responseTimeout(
                providerKind: .openAICompatible,
                openAICompatibleKind: "lmstudio"
            ),
            600
        )
        XCTAssertEqual(
            ProviderDefaults.LLM.responseTimeout(
                providerKind: .openAICompatible,
                openAICompatibleKind: "openai"
            ),
            60
        )
        XCTAssertEqual(
            ProviderDefaults.LLM.responseTimeout(
                providerKind: .openAICompatible,
                openAICompatibleKind: "openrouter"
            ),
            60
        )
    }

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
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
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
        XCTAssertEqual(query.tools?.first?.function.name, NearbyPlacesTool.name)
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
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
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
                    id: "nearby_places",
                    name: NearbyPlacesTool.name,
                    display_name: "Nearby Places",
                    description: "Finds nearby places using the user's current location.",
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

    func testMakeChatQueryMergesAdjacentSystemMessages() async {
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
            modelID: "local-model"
        )
        let messages: [ChatQuery.ChatCompletionMessageParam] = [
            .system(.init(content: .textContent("First"))),
            .system(.init(content: .textContent("Second"))),
            .system(.init(content: .textContent("Third"))),
            .user(.init(content: .string("Hello")))
        ]

        let query = await capability.makeChatQuery(
            kind: "openai",
            request: request,
            supportSnapshot: .unknown,
            messages: messages,
            maxOutputTokens: 128,
            temperature: 0.2
        )

        XCTAssertEqual(query.messages.count, 2)
        guard case let .system(systemMessage) = query.messages[0] else {
            return XCTFail("Expected merged system message")
        }
        guard case let .textContent(content) = systemMessage.content else {
            return XCTFail("Expected text system content")
        }
        XCTAssertEqual(content, "First\n\nSecond\n\nThird")
        guard case .user = query.messages[1] else {
            return XCTFail("Expected user message after merged system message")
        }
    }

    func testMakeChatQueryMergesSystemMessagesAroundConversationBoundaries() async {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI-compatible",
                baseURL: "https://api.openai.com/v1"
            )
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "gpt-4o-mini"
        )
        let messages: [ChatQuery.ChatCompletionMessageParam] = [
            .system(.init(content: .textContent("First"))),
            .system(.init(content: .textContent("Second"))),
            .user(.init(content: .string("Hello"))),
            .system(.init(content: .textContent("Late system"))),
            .assistant(.init(content: .textContent("Hi")))
        ]

        let query = await capability.makeChatQuery(
            kind: "openrouter",
            request: request,
            supportSnapshot: .unknown,
            messages: messages,
            maxOutputTokens: 128,
            temperature: 0.2
        )

        XCTAssertEqual(query.messages.count, 4)
        guard case let .system(firstSystem) = query.messages[0],
              case let .textContent(firstContent) = firstSystem.content
        else {
            return XCTFail("Expected merged leading system message")
        }
        XCTAssertEqual(firstContent, "First\n\nSecond")
        guard case .user = query.messages[1] else {
            return XCTFail("Expected user message")
        }
        guard case let .system(lateSystem) = query.messages[2],
              case let .textContent(lateContent) = lateSystem.content
        else {
            return XCTFail("Expected later system message")
        }
        XCTAssertEqual(lateContent, "Late system")
        guard case .assistant = query.messages[3] else {
            return XCTFail("Expected assistant message")
        }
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

    func testCreateResponseEventsRejectsDuplicateInFlightResponseID() async throws {
        let capability = OpenAICompatibleLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .openAICompatible,
                label: "OpenAI Compatible",
                baseURL: "https://example.com",
                authKind: .bearer,
                keychainRef: "openai-token",
                params: .init(openAICompatibleKind: "openai")
            ),
            keychain: KeychainClient(readToken: { _ in
                Thread.sleep(forTimeInterval: 0.5)
                return "token"
            })
        )

        let conversationID = UUID()
        let responseID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "gpt-4.1-mini",
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                history: [PromptChunk(role: .user, content: "Hi")]
            )
        )

        let firstEvents = try await capability.createResponseEvents(request)
        let firstConsumer = Task<Void, Never> {
            for await _ in firstEvents {}
        }

        try await Task.sleep(nanoseconds: 50_000_000)

        let duplicateEvents = try await capability.createResponseEvents(request)
        var duplicateTerminal: InferenceEvent?
        for await event in duplicateEvents {
            if event.isTerminal {
                duplicateTerminal = event
                break
            }
        }

        guard case let .failed(failed)? = duplicateTerminal else {
            XCTFail("Expected duplicate request to fail terminally, got \(String(describing: duplicateTerminal))")
            return
        }
        XCTAssertEqual(failed.conversationID, conversationID)
        XCTAssertEqual(failed.responseID, responseID)

        firstConsumer.cancel()
    }

    func testOpenAICompatibleMiddlewarePatchesMissingCreated() throws {
        let middleware = OpenAICompatibleResponseMiddleware(
            provider: "OpenAICompatible",
            logger: Logger(label: "Tests.OpenAICompatible")
        )
        let request = URLRequest(url: URL(string: "http://localhost:8080/v1/chat/completions")!)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )
        let data = Data(
            """
            {
              "id": "chatcmpl-local",
              "object": "chat.completion",
              "model": "local-model",
              "choices": [
                {
                  "index": 0,
                  "message": {
                    "role": "assistant",
                    "content": "pong"
                  },
                  "finish_reason": "stop"
                }
              ]
            }
            """.utf8
        )

        let intercepted = middleware.intercept(response: response, request: request, data: data)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(intercepted.data)) as? [String: Any]
        )

        XCTAssertNotNil(json["created"])
    }
}

private func decodeJSONValue(_ schema: JSONSchema) throws -> JSONValue {
    let data = try JSONEncoder().encode(schema)
    return try JSONValue(data: data, decoder: JSONDecoder())
}
