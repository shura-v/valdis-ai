import XCTest
@preconcurrency import SwiftAnthropic
import Logging
@testable import Valdis

final class AnthropicLlmCapabilityTests: XCTestCase {
    func testToolResultMessageBuildsToolResultAppendBackPayload() async throws {
        let capability = AnthropicLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .anthropic,
                label: "Anthropic",
                baseURL: "https://api.anthropic.com"
            )
        )

        let message = try await capability.makeToolResultMessage(
            for: ProviderToolCallPayload(
                id: "toolu_123",
                toolName: NearbyPlacesTool.name,
                arguments: .object([:])
            ),
            result: ToolExecutionResult(
                toolCallID: UUID(),
                toolName: NearbyPlacesTool.name,
                output: .object(["city": .string("Moscow")])
            )
        )

        let data = try JSONEncoder().encode(message)
        let json = try JSONValue(data: data, decoder: JSONDecoder())

        XCTAssertEqual(
            json,
            .object([
                "role": .string("user"),
                "content": .array([
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string("toolu_123"),
                        "content": .string("{\"city\":\"Moscow\"}")
                    ])
                ])
            ])
        )
    }

    func testToolCallsParsesToolUseBlocks() async throws {
        let capability = AnthropicLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .anthropic,
                label: "Anthropic",
                baseURL: "https://api.anthropic.com"
            )
        )
        let response = try JSONDecoder().decode(MessageResponse.self, from: Data("""
        {
          "id": "msg_123",
          "type": "message",
          "model": "claude-sonnet-4-5",
          "role": "assistant",
          "content": [
            {
              "type": "tool_use",
              "id": "toolu_123",
              "name": "\(NearbyPlacesTool.name)",
              "input": {
                "city": "Moscow",
                "radius": 5,
                "exact": true
              }
            }
          ],
          "stop_reason": "tool_use",
          "stop_sequence": null,
          "usage": {
            "input_tokens": 10,
            "output_tokens": 5,
            "inputTokens": 10,
            "outputTokens": 5
          }
        }
        """.utf8))

        let toolCalls = await capability.toolCalls(from: response)

        XCTAssertEqual(toolCalls, [
            ProviderToolCallPayload(
                id: "toolu_123",
                toolName: NearbyPlacesTool.name,
                arguments: .object([
                    "city": .string("Moscow"),
                    "radius": .number(5),
                    "exact": .bool(true)
                ])
            )
        ])
    }

    func testProviderStepResultsMapToolUseToToolLoopFailureInsteadOfEmptyContent() async throws {
        let capability = AnthropicLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .anthropic,
                label: "Anthropic",
                baseURL: "https://api.anthropic.com"
            ),
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        )
        let response = try JSONDecoder().decode(MessageResponse.self, from: Data("""
        {
          "id": "msg_123",
          "type": "message",
          "model": "claude-sonnet-4-5",
          "role": "assistant",
          "content": [
            {
              "type": "tool_use",
              "id": "toolu_123",
              "name": "\(NearbyPlacesTool.name)",
              "input": {
                "city": "Moscow"
              }
            }
          ],
          "stop_reason": "tool_use",
          "stop_sequence": null,
          "usage": {
            "inputTokens": 10,
            "outputTokens": 5
          }
        }
        """.utf8))

        let events = await capability.providerStepResults(
            from: response,
            request: LlmInferenceRequest(
                conversationID: UUID(),
                responseID: UUID(),
                requestID: UUID(),
                replyToMessageID: nil,
                modelID: "claude-sonnet-4-5"
            ),
            errorDetails: ["providerKind": "anthropic"],
            logger: Logger(label: "Tests.Anthropic")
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

    func testMakeMessageParameterIncludesEnabledTools() async throws {
        let capability = AnthropicLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .anthropic,
                label: "Anthropic",
                baseURL: "https://api.anthropic.com"
            )
        )
        let request = LlmInferenceRequest(
            conversationID: UUID(),
            responseID: UUID(),
            requestID: UUID(),
            replyToMessageID: nil,
            modelID: "claude-sonnet-4-5",
            promptEnvelope: PromptEnvelope(
                mode: .text,
                language: .appPreferred,
                systemPrompts: [],
                history: [
                    PromptChunk(role: .user, content: "What is nearby?")
                ]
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
                        "required": .array([]),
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
        let promptEnvelope = try XCTUnwrap(request.promptEnvelope)

        let payload = try await capability.makeMessageParameterPayload(
            request: request,
            promptEnvelope: promptEnvelope,
            maxTokens: 256,
            temperature: 0.2
        )
        let tools = payload.objectValue?["tools"]?.arrayValue
        XCTAssertEqual(tools?.count, 1)
        XCTAssertEqual(tools?.first?.objectValue?["name"]?.stringValue, NearbyPlacesTool.name)
    }

    func testCreateResponseEventsRejectsDuplicateInFlightResponseID() async throws {
        let capability = AnthropicLlmCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .anthropic,
                label: "Anthropic",
                baseURL: "https://api.anthropic.com",
                authKind: .bearer,
                keychainRef: "anthropic-token"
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
            modelID: "claude-sonnet-4-5",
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
}

private extension JSONValue {
    var objectValue: [String: JSONValue]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }
}
