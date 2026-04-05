import XCTest
@testable import Valdis

final class OllamaLlmCapabilityTests: XCTestCase {
    func testPromptMessageEncodesToolCallsUsingSnakeCaseKey() throws {
        let message = OllamaPromptBuilder.Message(
            role: .assistant,
            content: "",
            toolCalls: [
                OllamaPromptBuilder.Message.ToolCall(
                    function: .init(
                        name: NearbyPlacesTool.name,
                        arguments: .object(["city": .string("Moscow")])
                    )
                )
            ]
        )

        let data = try JSONEncoder().encode(message)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(json.contains("\"tool_calls\""))
        XCTAssertFalse(json.contains("\"toolCalls\""))
    }

    func testToolResultMessageBuildsToolRoleAppendBackPayload() async throws {
        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            )
        )

        let message = try await capability.makeToolResultMessage(
            for: ProviderToolCallPayload(
                id: "ollama-tool-call-0",
                toolName: NearbyPlacesTool.name,
                arguments: .object([:])
            ),
            result: ToolExecutionResult(
                toolCallID: UUID(),
                toolName: NearbyPlacesTool.name,
                output: .object(["city": .string("Moscow")])
            )
        )

        XCTAssertEqual(
            message,
            OllamaPromptBuilder.Message(role: .tool, content: "{\"city\":\"Moscow\"}")
        )
    }

    func testToolCallsParsesIncomingResponsePayload() async throws {
        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            )
        )
        let response = try JSONDecoder().decode(OllamaChatResponse.self, from: Data("""
        {
          "message": {
            "content": "",
            "tool_calls": [
              {
                "function": {
                  "name": "\(NearbyPlacesTool.name)",
                  "arguments": {
                    "city": "Moscow",
                    "radius": 5
                  }
                }
              }
            ]
          },
          "eval_count": 2
        }
        """.utf8))

        let toolCalls = await capability.toolCalls(from: response)

        XCTAssertEqual(toolCalls, [
            ProviderToolCallPayload(
                id: "ollama-tool-call-0",
                toolName: NearbyPlacesTool.name,
                arguments: .object([
                    "city": .string("Moscow"),
                    "radius": .number(5)
                ])
            )
        ])
    }

    func testOllamaChatResponseDecodesThinkingAndDoneReason() throws {
        let response = try JSONDecoder().decode(OllamaChatResponse.self, from: Data("""
        {
          "message": {
            "content": "",
            "thinking": "Let me think"
          },
          "done_reason": "stop",
          "eval_count": 2
        }
        """.utf8))

        XCTAssertEqual(response.message.thinking, "Let me think")
        XCTAssertEqual(response.doneReason, "stop")
    }

    func testToolCallsParsesExactJsonToolCallFromMessageContentForEnabledTool() async throws {
        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            )
        )
        let response = try JSONDecoder().decode(OllamaChatResponse.self, from: Data("""
        {
          "message": {
            "content": "{\\"name\\":\\"\(CurrentDateTimeTool.name)\\",\\"arguments\\":{}}"
          },
          "eval_count": 2
        }
        """.utf8))

        let toolCalls = await capability.toolCalls(
            from: response,
            enabledTools: [
                ToolDefinitionDTO(
                    id: "current_date_time",
                    name: CurrentDateTimeTool.name,
                    display_name: "Current date and time",
                    description: "",
                    input_schema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                        "additionalProperties": .bool(false)
                    ]),
                    enabled: true
                )
            ]
        )

        XCTAssertEqual(toolCalls, [
            ProviderToolCallPayload(
                id: "ollama-text-tool-call-0",
                toolName: CurrentDateTimeTool.name,
                arguments: .object([:])
            )
        ])
    }

    func testCreateResponseEventsTreatsExactJsonToolCallContentAsToolCall() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let responsePayload = """
        {"message":{"content":"{\\"name\\":\\"\(CurrentDateTimeTool.name)\\",\\"arguments\\":{}}"},"eval_count":2}
        """.data(using: .utf8)!
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (responsePayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )

        let conversationID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "What time is it?",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                systemPrompts: [PromptChunk(role: .system, content: "GLOBAL_PROMPT")],
                history: [PromptChunk(role: .user, content: "What time is it?")],
                numKeepTokens: nil
            ),
            tools: [
                ToolDefinitionDTO(
                    id: "current_date_time",
                    name: CurrentDateTimeTool.name,
                    display_name: "Current date and time",
                    description: "",
                    input_schema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                        "additionalProperties": .bool(false)
                    ]),
                    enabled: true
                )
            ]
        )

        let events = try await capability.createResponseEvents(request)
        var collected: [InferenceEvent] = []
        for await event in events {
            collected.append(event)
        }

        guard case let .toolCall(payload)? = collected.first else {
            XCTFail("Expected toolCall event, got \(collected)")
            return
        }
        XCTAssertEqual(payload.toolName, CurrentDateTimeTool.name)
        XCTAssertEqual(payload.arguments, .object([:]))
        XCTAssertFalse(
            collected.contains {
                if case let .textDelta(delta) = $0 {
                    return delta.text == "{\"name\":\"\(CurrentDateTimeTool.name)\",\"arguments\":{}}"
                }
                return false
            }
        )
        XCTAssertFalse(
            collected.contains {
                if case let .completed(message, _) = $0 {
                    return message.text == "{\"name\":\"\(CurrentDateTimeTool.name)\",\"arguments\":{}}"
                }
                return false
            }
        )
    }

    func testListModelsReturnsSortedIDs() async throws {
        let modelsPayload = """
        {"models":[{"name":"mistral"},{"name":"llama"}]}
        """.data(using: .utf8)!
        let showPayload = """
        {"capabilities":["completion","vision"]}
        """.data(using: .utf8)!

        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            ),
            networkClient: .init(
                data: { request in
                    let path = request.url?.path
                    XCTAssertTrue(path == "/api/tags" || path == "/api/show")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    if path == "/api/tags" {
                        return (modelsPayload, response)
                    }
                    return (showPayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for listModels")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let models = try await capability.listModels(LlmModelListRequest(requestID: UUID()))
        XCTAssertEqual(models.map(\.id), ["llama", "mistral"])
        XCTAssertEqual(models.first?.supportedInputs.text, .supported)
        XCTAssertEqual(models.first?.supportedInputs.image, .supported)
    }

    func testListModelsHidesCloudTagsWhenCloudBootstrapDisabled() async throws {
        let modelsPayload = """
        {"models":[{"name":"qwen3.5:cloud"},{"name":"qwen3.5:latest"},{"name":"gemma4:31b"}]}
        """.data(using: .utf8)!
        let showPayload = """
        {"capabilities":["completion"]}
        """.data(using: .utf8)!

        let capability = OllamaLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: "Test Ollama",
                baseURL: "http://localhost"
            ),
            networkClient: .init(
                data: { request in
                    let path = request.url?.path
                    XCTAssertTrue(path == "/api/tags" || path == "/api/show")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    if path == "/api/tags" {
                        return (modelsPayload, response)
                    }
                    return (showPayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for listModels")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            isCloudProviderBootstrapEnabled: { false }
        )

        let models = try await capability.listModels(LlmModelListRequest(requestID: UUID()))
        XCTAssertEqual(models.map(\.id), ["gemma4:31b", "qwen3.5:latest"])
    }

    func testCreateResponseReturnsCompletedResult() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let tagsPayload = """
        {"models":[{"name":"llama"}]}
        """.data(using: .utf8)!
        let showPayload = """
        {"capabilities":["completion","tools"]}
        """.data(using: .utf8)!
        let responsePayload = """
        {"message":{"content":"Hello world"},"eval_count":2}
        """.data(using: .utf8)!
        let conversationID = UUID()
        let history: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 0,
                isDeleted: false,
                role: .user,
                text: "Hi",
                createdAt: Date(),
                updatedAt: Date()
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                isDeleted: false,
                role: .assistant,
                text: "Hello!",
                createdAt: Date(),
                updatedAt: Date()
            )
        ]

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Hi"),
                PromptChunk(role: .assistant, content: "Hello!")
            ],
            numKeepTokens: 128
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    switch request.url?.path {
                    case "/api/tags":
                        return (tagsPayload, response)
                    case "/api/show":
                        return (showPayload, response)
                    case "/api/chat":
                        XCTAssertEqual(request.httpMethod, "POST")
                        let body = try XCTUnwrap(request.httpBody)
                        let payload = try JSONDecoder().decode(TestChatRequest.self, from: body)
                        XCTAssertEqual(payload.model, "llama")
                        XCTAssertEqual(payload.messages.count, envelope.systemPrompts.count + envelope.history.count)
                        XCTAssertEqual(payload.messages.first?.role, "system")
                        XCTAssertEqual(payload.messages.first?.content, "GLOBAL_PROMPT")
                        XCTAssertEqual(payload.tools?.count, 1)
                        XCTAssertEqual(payload.tools?.first?.function.name, NearbyPlacesTool.name)
                        XCTAssertFalse(payload.stream)
                        XCTAssertEqual(payload.options?.num_keep, 128)
                        XCTAssertEqual(payload.options?.num_predict, 1_000)
                        return (responsePayload, response)
                    default:
                        XCTFail("Unexpected path \(String(describing: request.url?.path))")
                        return (responsePayload, response)
                    }
                },
                stream: { request in
                    XCTFail("Stream should not be requested for chat completions \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )

        _ = try await capability.listModels(LlmModelListRequest(requestID: UUID()))

        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            params: LLMParams(maxPromptTokens: 32_768),
            history: history,
            promptEnvelope: envelope,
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
                    id: "disabled",
                    name: "disabled_tool",
                    display_name: "Disabled",
                    description: "Should not be sent.",
                    input_schema: .object([
                        "type": .string("object")
                    ]),
                    enabled: false
                )
            ]
        )

        let events = try await capability.createResponseEvents(request)
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .completed(message, completion) = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }

        XCTAssertEqual(message.conversationID, conversationID)
        XCTAssertEqual(message.role, MessageRole.assistant)
        XCTAssertEqual(message.text, "Hello world")
        XCTAssertEqual(completion.conversationID, conversationID)
        XCTAssertEqual(completion.responseID, responseID)
    }

    func testCreateResponseOmitsToolsForModelWithoutToolCapability() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let tagsPayload = """
        {"models":[{"name":"llama"}]}
        """.data(using: .utf8)!
        let showPayload = """
        {"capabilities":["completion"]}
        """.data(using: .utf8)!
        let responsePayload = """
        {"message":{"content":"Hello world"},"eval_count":2}
        """.data(using: .utf8)!

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    switch request.url?.path {
                    case "/api/tags":
                        return (tagsPayload, response)
                    case "/api/show":
                        return (showPayload, response)
                    case "/api/chat":
                        let body = try XCTUnwrap(request.httpBody)
                        let payload = try JSONDecoder().decode(TestChatRequest.self, from: body)
                        XCTAssertNil(payload.tools)
                        return (responsePayload, response)
                    default:
                        XCTFail("Unexpected path \(String(describing: request.url?.path))")
                        return (responsePayload, response)
                    }
                },
                stream: { request in
                    XCTFail("Stream should not be requested for chat completions \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            dateProvider: { Date(timeIntervalSince1970: 0) },
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )

        _ = try await capability.listModels(LlmModelListRequest(requestID: UUID()))

        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: UUID(),
            modelID: "llama",
            params: nil,
            history: [],
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                systemPrompts: [PromptChunk(role: .system, content: "GLOBAL_PROMPT")],
                history: [PromptChunk(role: .user, content: "Hi")],
                numKeepTokens: nil
            ),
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
                )
            ]
        )

        let events = try await capability.createResponseEvents(request)
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case .completed = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }
    }

    func testCreateResponseFailsForEmptyAssistantContentWithoutImages() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let responsePayload = """
        {"message":{"content":""},"eval_count":1000}
        """.data(using: .utf8)!
        let conversationID = UUID()
        let messageID = UUID()

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Hi")
            ],
            numKeepTokens: 128
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (responsePayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let events = try await capability.createResponseEvents(request)
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .failed(payload) = result else {
            XCTFail("Expected failed result, got \(result)")
            return
        }

        XCTAssertEqual(
            payload.error.message,
            "Assistant returned empty content. Try increasing Max Response Tokens in Settings."
        )
        XCTAssertEqual(
            payload.error.details["app_error_code"],
            AppErrorCode.provider(.emptyAssistantContent).stableCode
        )
    }

    func testCreateResponseFailsWhenModelReturnsThinkingWithoutFinalAnswer() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let responsePayload = """
        {"message":{"content":"","thinking":"I should answer briefly."},"done_reason":"stop","eval_count":1000}
        """.data(using: .utf8)!
        let conversationID = UUID()
        let messageID = UUID()

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Hi")
            ],
            numKeepTokens: 128
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (responsePayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let events = try await capability.createResponseEvents(request)
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .failed(payload) = result else {
            XCTFail("Expected failed result, got \(result)")
            return
        }

        XCTAssertEqual(
            payload.error.message,
            "Model returned thinking without a final answer. Disable thinking for this model or choose another model, then try again."
        )
        XCTAssertEqual(
            payload.error.details["app_error_code"],
            AppErrorCode.provider(.thinkingWithoutFinalAnswer).stableCode
        )
        XCTAssertEqual(payload.error.details["provider_done_reason"], "stop")
        XCTAssertEqual(payload.error.details["provider_has_thinking"], "true")
    }

    func testCreateResponsePersistsOutputImagesAndPropagatesAttachmentIDs() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let rawBytes = Data("image-bytes".utf8)
        let responsePayload = """
        {"message":{"content":"Here you go","images":["\(rawBytes.base64EncodedString())"]},"eval_count":2}
        """.data(using: .utf8)!

        let savedSnapshots = LockedValue<[AttachmentSnapshot]>([])
        let storageAttachments = StorageAttachmentsClient(
            snapshot: { _ in nil },
            snapshots: { _ in [] },
            upsert: { snapshot in
                savedSnapshots.withValue { $0.append(snapshot) }
            },
            delete: { _ in },
            deleteMany: { _ in },
            assignConversation: { _, _ in }
        )

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Draw")
            ],
            numKeepTokens: 128
        )
        let conversationID = UUID()
        let userMessageID = UUID()
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (responsePayload, response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            storageAttachments: storageAttachments
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: userMessageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: userMessageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Draw",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let events = try await capability.createResponseEvents(request)
        let collected = await LlmResponseResult.collect(from: events)
        let result = try XCTUnwrap(collected)
        guard case let .completed(message, _) = result else {
            XCTFail("Expected completed result, got \(result)")
            return
        }

        XCTAssertEqual(message.text, "Here you go")
        XCTAssertEqual(message.message.attachment_ids.count, 1)

        let snapshots = savedSnapshots.get()
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.conversationId, conversationID)
        XCTAssertEqual(snapshots.first?.id, message.message.attachment_ids.first)
        XCTAssertEqual(snapshots.first?.byteSize, Int64(rawBytes.count))
    }

    func testCreateResponseCancellationReturnsCancelledResult() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let didAttemptChat = LockedValue(false)
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    didAttemptChat.set(true)
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    try await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTFail("Stream should not be requested for chat completions \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Cancel")
            ],
            numKeepTokens: 64
        )
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Cancel",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let events = try await capability.createResponseEvents(request)
        let resultTask = Task<LlmResponseResult?, Never> {
            await LlmResponseResult.collect(from: events)
        }
        let didStartRequest = await waitUntil(timeout: 1) {
            didAttemptChat.get()
        }
        XCTAssertTrue(didStartRequest, "Expected provider request to start before cancellation")
        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let collected = await resultTask.value
        let outcome = try XCTUnwrap(collected)
        guard case let .cancelled(cancelled) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }

        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
        XCTAssertTrue(didAttemptChat.get())
    }

    func testCreateResponseCancellationBeforeTaskStartsStillCancels() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let didRequestData = LockedValue(false)

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    didRequestData.set(true)
                    XCTFail("Chat request should not start when cancellation precedes createResponse")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { _ in
                    XCTFail("Stream should not start when cancellation precedes createResponse")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Cancel")
            ],
            numKeepTokens: 64
        )
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Cancel",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let resultTask = Task {
            try await Task.sleep(nanoseconds: 20_000_000)
            let events = try await capability.createResponseEvents(request)
            let collected = await LlmResponseResult.collect(from: events)
            return try XCTUnwrap(collected)
        }

        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let outcome = try await resultTask.value
        guard case let .cancelled(cancelled) = outcome else {
            XCTFail("Expected cancelled result, got \(outcome)")
            return
        }

        XCTAssertFalse(didRequestData.get())
        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
    }

    func testCreateResponseEventsCancellationCancelsUnderlyingProviderTask() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let didAttemptChat = LockedValue(false)

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    didAttemptChat.set(true)
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    try await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTFail("Stream should not be requested for chat completions \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Cancel")
            ],
            numKeepTokens: 64
        )
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Cancel",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let events = try await capability.createResponseEvents(request)

        let resultTask = Task<[InferenceEvent], Never> {
            var collected: [InferenceEvent] = []
            for await event in events {
                collected.append(event)
            }
            return collected
        }

        let didStartRequest = await waitUntil(timeout: 1) {
            didAttemptChat.get()
        }
        XCTAssertTrue(didStartRequest, "Expected provider request to start before cancellation")
        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let collected = await resultTask.value
        guard case let .cancelled(cancelled)? = collected.first(where: \.isTerminal) else {
            XCTFail("Expected cancelled terminal event, got \(collected)")
            return
        }

        XCTAssertTrue(didAttemptChat.get())
        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
    }

    func testCreateResponseEventsCancellationBeforeTaskStartsReturnsCancelledTerminalEvent() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let didRequestData = LockedValue(false)

        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    didRequestData.set(true)
                    XCTFail("Chat request should not start when cancellation precedes event stream startup")
                    let response = HTTPURLResponse(
                        url: request.url ?? URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { _ in
                    XCTFail("Stream should not start when cancellation precedes event stream startup")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                PromptChunk(role: .system, content: "GLOBAL_PROMPT")
            ],
            history: [
                PromptChunk(role: .user, content: "Cancel")
            ],
            numKeepTokens: 64
        )
        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Cancel",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
            promptEnvelope: envelope
        )

        let streamTask = Task {
            try await Task.sleep(nanoseconds: 20_000_000)
            return try await capability.createResponseEvents(request)
        }

        try await capability.cancelResponse(
            LlmResponseCancellation(
                conversationID: conversationID,
                responseID: responseID
            )
        )

        let events = try await streamTask.value
        var terminal: InferenceEvent?
        for await event in events {
            if event.isTerminal {
                terminal = event
                break
            }
        }

        guard case let .cancelled(cancelled)? = terminal else {
            XCTFail("Expected cancelled terminal event, got \(String(describing: terminal))")
            return
        }

        XCTAssertFalse(didRequestData.get())
        XCTAssertEqual(cancelled.conversationID, conversationID)
        XCTAssertEqual(cancelled.responseID, responseID)
    }

    func testCreateResponseEventsRejectsDuplicateInFlightResponseID() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    try await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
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

    func testCreateResponseEventsTerminationClearsTrackedEventTask() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )
        let capability = OllamaLlmCapability(
            snapshot: snapshot,
            networkClient: .init(
                data: { request in
                    XCTAssertEqual(request.url?.path, "/api/chat")
                    try await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { _ in
                    XCTFail("Stream should not be requested for chat completions")
                    let response = HTTPURLResponse(
                        url: URL(string: "http://localhost")!,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            )
        )

        let conversationID = UUID()
        let responseID = UUID()
        let messageID = UUID()
        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: UUID(),
            replyToMessageID: messageID,
            modelID: "llama",
            history: [
                MessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    seq: 0,
                    isDeleted: false,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ],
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
        firstConsumer.cancel()

        try await Task.sleep(nanoseconds: 50_000_000)

        let secondEvents = try await capability.createResponseEvents(request)
        let secondConsumer = Task<Void, Never> {
            for await _ in secondEvents {}
        }
        secondConsumer.cancel()
    }

    func testLiveFactoryReturnsOllamaCapabilityForHTTPDescriptor() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Test Ollama",
            baseURL: "http://localhost"
        )

        let fallbackURL = URL(string: "http://localhost")!
        let factory = LlmCapabilityFactory.live(
            networkClient: .init(
                data: { request in
                    XCTFail("Unexpected data request: \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? fallbackURL,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                },
                stream: { request in
                    XCTFail("Unexpected stream request: \(String(describing: request.url))")
                    let response = HTTPURLResponse(
                        url: request.url ?? fallbackURL,
                        statusCode: 500,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    let stream = AsyncThrowingStream<Data, Error> { continuation in
                        continuation.finish()
                    }
                    return (stream, response)
                }
            ),
            conversations: .testValue,
            transportFactory: TransportFactory(http: { _ in StubRestConnection() })
        )

        let (capability, _) = try await factory.make(snapshot)
        XCTAssertTrue(capability is OllamaLlmCapability)
    }

    func testLiveFactoryReturnsServerBackedCapability() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server-backed",
            baseURL: "wss://example.com"
        )

        let factory = LlmCapabilityFactory.live(
            conversations: .testValue,
            transportFactory: TransportFactory(serverBackedRemote: { _ in StubWebSocketConnection() })
        )

        let (capability, _) = try await factory.make(snapshot)
        XCTAssertTrue(capability is ServerBackedLlmCapability)
    }
}

private struct TestChatRequest: Decodable {
    struct Tool: Decodable {
        struct Function: Decodable {
            let name: String
            let description: String
            let parameters: JSONValue
        }

        let type: String
        let function: Function
    }

    struct Message: Decodable {
        let role: String
        let content: String
    }

    struct Options: Decodable {
        let num_keep: Int?
        let num_predict: Int?
    }

    let model: String
    let messages: [Message]
    let tools: [Tool]?
    let stream: Bool
    let options: Options?
}

private struct StubRestConnection: RestConnection {
    let policy: SessionPolicy

    init(policy: SessionPolicy = SessionPolicy()) {
        self.policy = policy
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream<RealtimeSessionEvent> { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func execute(_ command: RestCommand) async throws -> RealtimeSessionEvent? {
        _ = command
        return nil
    }

    func shutdown() async {}
}

private struct StubWebSocketConnection: WebSocketConnection {
    let policy: SessionPolicy

    init(policy: SessionPolicy = SessionPolicy()) {
        self.policy = policy
    }

    func send(_ command: TransportCommand) async throws {
        _ = command
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        AsyncStream<RealtimeSessionEvent> { continuation in
            continuation.finish()
        }
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream<ProvisionEvent> { continuation in
            continuation.finish()
        }
    }

    func cancel(id: TransportCancellation) {
        _ = id
    }

    func shutdown() async {}
}
