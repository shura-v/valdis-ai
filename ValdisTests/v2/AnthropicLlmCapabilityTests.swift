import XCTest
@testable import Valdis

final class AnthropicLlmCapabilityTests: XCTestCase {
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
                    id: "location",
                    name: "location",
                    display_name: "Location",
                    description: "Returns the user's current location.",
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
        XCTAssertEqual(tools?.first?.objectValue?["name"]?.stringValue, "location")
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
