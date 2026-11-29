import AnyLanguageModel
import Foundation
import HTTPTypes
import Security
import XCTest
@testable import Valdis

final class HttpLlmCapabilityTests: XCTestCase {
    func testCompletionsUsesConfiguredAPIAndPrefix() async throws {
        try await assertGeneration(.completions, fixture: .completions, baseURL: "https://fixture.invalid/proxy/v1")
    }

    func testResponsesUsesConfiguredAPIAndPrefix() async throws {
        try await assertGeneration(.responses, fixture: .responses, baseURL: "https://fixture.invalid/proxy/v1")
    }

    func testAnthropicUsesConfiguredAPIAndPrefix() async throws {
        try await assertGeneration(.anthropic, fixture: .anthropic, baseURL: "https://fixture.invalid/proxy")
    }

    func testAnthropicSendsInstructionsInTopLevelSystemWithoutDuplicatingUserMessage() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [AnyLanguageModelFixtureAPI.anthropic.finalResponse])
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: .anthropic, baseURL: "https://fixture.invalid/proxy"),
            transport: transport
        )
        let envelope = PromptEnvelope(
            mode: .text,
            language: .appPreferred,
            systemPrompts: [
                .init(role: .system, content: "App system instructions"),
                .init(role: .system, content: "Summary marker"),
            ],
            history: [
                .init(role: .user, content: "Hello Claude"),
            ]
        )
        _ = try await capability.respond(modelID: "fixture-model", to: envelope)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.http.path, "/proxy/v1/messages")
        let body = try XCTUnwrap(
            JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: XCTUnwrap(request.body)).objectValue
        )
        let systemValue = try XCTUnwrap(body["system"], "Anthropic POST must include top-level system field")
        let systemJSON = String(decoding: try JSONEncoder().encode(systemValue), as: UTF8.self)
        XCTAssertTrue(systemJSON.contains("App system instructions"))
        XCTAssertTrue(systemJSON.contains("Summary marker"))

        let messages = try XCTUnwrap(body["messages"]?.arrayValue)
        XCTAssertEqual(messages.count, 1)
        let messagesJSON = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        XCTAssertFalse(messagesJSON.contains("App system instructions"))
        XCTAssertFalse(messagesJSON.contains("Summary marker"))
        XCTAssertEqual(messages.first?.objectValue?["role"], .string("user"))
        XCTAssertTrue(messagesJSON.contains("Hello Claude"))
    }

    func testInvalidBaseURLFailsWithoutDefaultEndpoint() {
        for baseURL in ["", "localhost:1234", "file:///tmp/model", "https:///", "/v1"] {
            XCTAssertThrowsError(try HttpLlmCapability.Configuration(apiType: .completions, baseURL: baseURL)) { error in
                XCTAssertEqual((error as? AppError)?.code, .provider(.invalidBaseURL))
            }
        }
    }

    func testAnonymousGenerationPreservesTrailingSlashPrefixWithoutEmptyHeaders() async throws {
        for (apiType, fixture, baseURL) in fixtures {
            for suffix in ["", "/"] {
                let transport = AnyLanguageModelFixtureTransport(responses: [fixture.finalResponse])
                let configuration = try HttpLlmCapability.Configuration(apiType: apiType, baseURL: baseURL + suffix)
                let capability = HttpLlmCapability(
                    configuration: configuration,
                    keychain: KeychainClient { _ in
                        XCTFail("Anonymous configuration must not access Keychain")
                        return nil
                    },
                    transport: transport
                )
                let result = try await capability.respond(modelID: "fixture-model", to: prompt)
                XCTAssertEqual(result, "Paris is warmer.")
                let request = try XCTUnwrap(transport.requests.first)
                XCTAssertEqual(transport.requests.count, 1)
                XCTAssertEqual(request.http.path, fixture.requestPath)
                XCTAssertNil(request.http.headerFields[.authorization])
                XCTAssertNil(request.http.headerFields[HTTPField.Name("x-api-key")!])
                XCTAssertEqual(request.timeout, .seconds(600))
                XCTAssertNil(request.http.headerFields[HTTPField.Name("HTTP-Referer")!])
                XCTAssertNil(request.http.headerFields[HTTPField.Name("X-Title")!])
            }
        }
    }

    func testControlledFieldsAndMalformedExtensionsFailBeforeSending() async throws {
        let payloads = [
            #"{"stream":true}"#, #"{"model":"replacement"}"#, #"{"messages":[]}"#,
            #"{"input":[]}"#, #"{"instructions":"replacement"}"#, #"{"tools":[]}"#,
            #"{"system":"replacement"}"#, #"{"store":true}"#,
            #"{"previous_response_id":"other-response"}"#, #"{"temperature":0.9}"#,
            #"{"max_tokens":20}"#, #"{"custom":"truncated""#, "[]", "null"
        ]
        for (apiType, fixture, baseURL) in fixtures {
            let transport = AnyLanguageModelFixtureTransport(responses: [fixture.finalResponse])
            let reads = LockedValue(0)
            let configuration = try HttpLlmCapability.Configuration(apiType: apiType, baseURL: baseURL, keychainRef: "fixture-key")
            let capability = HttpLlmCapability(configuration: configuration, keychain: KeychainClient { _ in
                reads.withValue { $0 += 1 }
                return "secret"
            }, transport: transport)
            for payload in payloads {
                do {
                    _ = try await capability.respond(modelID: "fixture-model", to: prompt, extensions: Data(payload.utf8))
                    XCTFail("Invalid extensions must fail: \(payload)")
                } catch {
                    XCTAssertEqual((error as? AppError)?.code, .inference(.invalidRequest))
                }
            }
            XCTAssertTrue(transport.requests.isEmpty)
            XCTAssertEqual(reads.get(), 0)
        }
    }

    func testAuthorizationErrorsNeverRetryAnonymously() async throws {
        let failures: [(HTTPResponse.Status, AppErrorCode)] = [
            (.unauthorized, .auth(.unauthorized)), (.forbidden, .auth(.forbidden))
        ]
        for (apiType, _, baseURL) in fixtures {
            for (status, expectedCode) in failures {
                let transport = AnyLanguageModelFixtureTransport(responses: [#"{"error":{"message":"Denied"}}"#], status: status)
                let reads = LockedValue(0)
                let configuration = try HttpLlmCapability.Configuration(apiType: apiType, baseURL: baseURL, keychainRef: "fixture-key")
                let capability = HttpLlmCapability(configuration: configuration, keychain: KeychainClient { _ in
                    reads.withValue { $0 += 1 }
                    return "secret"
                }, transport: transport)
                do {
                    _ = try await capability.respond(modelID: "fixture-model", to: prompt)
                    XCTFail("Authorization failure must be returned")
                } catch {
                    XCTAssertEqual((error as? AppError)?.code, expectedCode)
                }
                XCTAssertEqual(reads.get(), 1)
                XCTAssertEqual(transport.requests.count, 1)
            }
        }
    }

    func testMissingOrUnreadableReferencedKeyFailsBeforeHTTP() async throws {
        for failsRead in [false, true] {
            let reads = LockedValue(0)
            let transport = AnyLanguageModelFixtureTransport(responses: [])
            let configuration = try HttpLlmCapability.Configuration(
                apiType: .completions, baseURL: "https://fixture.invalid/v1", keychainRef: "fixture-key"
            )
            let capability = HttpLlmCapability(configuration: configuration, keychain: KeychainClient { _ in
                reads.withValue { $0 += 1 }
                if failsRead { throw KeychainError.unexpectedStatus(errSecInteractionNotAllowed) }
                return nil
            }, transport: transport)
            do {
                _ = try await capability.respond(modelID: "fixture-model", to: prompt)
                XCTFail("A configured credential cannot silently become anonymous")
            } catch {
                XCTAssertEqual((error as? AppError)?.code, .provider(.credentialUnavailable))
            }
            XCTAssertEqual(reads.get(), 1)
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    func testMalformedJSONAndUnexpectedSSEUseAppError() async throws {
        for (apiType, fixture, baseURL) in fixtures {
            let failures: [(String, String, AppErrorCode)] = [
                (#"{"id":"truncated""#, "application/json", .inference(.decodingFailure)),
                (fixture.finalResponse, "text/event-stream; charset=utf-8", .provider(.invalidResponse))
            ]
            for (response, contentType, expectedCode) in failures {
                let transport = AnyLanguageModelFixtureTransport(responses: [response], contentType: contentType)
                let capability = HttpLlmCapability(
                    configuration: try .init(apiType: apiType, baseURL: baseURL), transport: transport
                )
                do {
                    _ = try await capability.respond(modelID: "fixture-model", to: prompt)
                    XCTFail("Invalid response must not produce a successful answer")
                } catch {
                    XCTAssertEqual((error as? AppError)?.code, expectedCode)
                }
                XCTAssertEqual(transport.requests.count, 1)
            }
        }
    }

    func testInvalidGenerationInputNeverSends() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [])
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: .completions, baseURL: "https://fixture.invalid/v1"), transport: transport
        )
        let inputs: [(String, LLMParams)] = [
            ("", .init()), (" ", .init()),
            ("fixture-model", .init(temperature: .nan)), ("fixture-model", .init(maxOutputTokens: 0))
        ]
        for (modelID, params) in inputs {
            do {
                _ = try await capability.respond(modelID: modelID, to: prompt, params: params)
                XCTFail("Invalid model or parameters must fail before HTTP")
            } catch {
                XCTAssertEqual((error as? AppError)?.code, .inference(.invalidRequest))
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    private var prompt: PromptEnvelope {
        .init(mode: .text, language: .appPreferred, history: [.init(role: .user, content: "Compare both cities.")])
    }

    func testNextTurnUsesEditedHistoryAndKeepsEachImageWithItsMessage() async throws {
        let earlier = UUID(), current = UUID()
        let earlierBytes = Data("prior image".utf8), currentBytes = Data("current image".utf8)
        let resolver = AttachmentBinaryResolver { ids in
            ids.map { id in
                ResolvedAttachmentBinary(id: id, kind: .image, mimeType: "image/png", fileURL: URL(fileURLWithPath: "/unused"), bytes: id == earlier ? earlierBytes : currentBytes)
            }
        }
        for (type, api, baseURL) in fixtures {
            let transport = AnyLanguageModelFixtureTransport(responses: [api.finalResponse, api.finalResponse])
            let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: baseURL), transport: transport, attachmentBinaryResolver: resolver)
            var envelope = PromptEnvelope(mode: .text, language: .appPreferred, systemPrompts: [.init(role: .system, content: "Summary marker")], history: [
                .init(role: .user, content: "Old context"), .init(role: .assistant, content: "Prior reply"),
                .init(role: .user, content: "Previous photo", attachmentIDs: [earlier]),
                .init(role: .user, content: "Current photo", attachmentIDs: [current])
            ])
            _ = try await capability.respond(modelID: "fixture-model", to: envelope)
            envelope.history[0].content = "Edited context"
            _ = try await capability.respond(modelID: "fixture-model", to: envelope)
            XCTAssertEqual(transport.requests.count, 2)
            for (index, request) in transport.requests.enumerated() {
                let body = try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: XCTUnwrap(request.body))
                let messages = try XCTUnwrap(body.objectValue?[type == .responses ? "input" : "messages"]?.arrayValue)
                let users = try messages.filter { $0.objectValue?["role"] == .string("user") }.map {
                    String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
                }
                let data = try XCTUnwrap(request.body)
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                attachment.name = "\(type) context turn \(index + 1)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let json = String(decoding: data, as: UTF8.self)
                XCTAssertEqual(json.components(separatedBy: index == 0 ? "Old context" : "Edited context").count, 2)
                XCTAssertFalse(json.contains(index == 0 ? "Edited context" : "Old context"))
                XCTAssertFalse(json.contains("Paris is warmer."))
                for text in ["Summary marker", "Prior reply", "Previous photo", "Current photo", earlierBytes.base64EncodedString(), currentBytes.base64EncodedString()] {
                    XCTAssertEqual(json.components(separatedBy: text).count, 2, "\(type): \(text)")
                }
                let previous = try XCTUnwrap(users.first(where: { $0.contains("Previous photo") }))
                let latest = try XCTUnwrap(users.last)
                XCTAssertTrue(previous.contains(earlierBytes.base64EncodedString()))
                XCTAssertTrue(latest.contains("Current photo") && latest.contains(currentBytes.base64EncodedString()))
            }
        }
    }

    func testToolRoundsUseAppResultsAndReturnOneFullAnswer() async throws {
        for (type, api, baseURL) in fixtures {
            let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, api.secondToolRound, api.finalResponse])
            let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: baseURL), transport: transport)
            let calls = LockedValue<[ProviderToolCallPayload]>([])
            let tool = try AnyLanguageModelFixtureTool()
            let final = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [tool]) { call in
                calls.withValue { $0.append(call) }
                return .success(.init(toolCallID: UUID(), toolName: call.toolName, output: call.arguments))
            }
            XCTAssertEqual(final, "Checking both cities.Paris is warmer.")
            XCTAssertEqual(calls.get().map(\.id), ["call_1", "call_2", "call_3"])
            XCTAssertEqual(calls.get().map(\.arguments), ["Paris", "London", "Rome"].map { .object(["city": .string($0)]) })
            XCTAssertEqual(transport.requests.count, 3)
            XCTAssertEqual(tool.executions.get(), 0)
        }
    }

    func testCompletionsRejectsDuplicateCallID() async throws { try await checkDuplicateCallID(.completions, fixture: .completions) }
    func testResponsesRejectsDuplicateCallID() async throws { try await checkDuplicateCallID(.responses, fixture: .responses) }
    func testAnthropicRejectsDuplicateCallID() async throws { try await checkDuplicateCallID(.anthropic, fixture: .anthropic) }

    private func checkDuplicateCallID(_ type: LlmAPIType, fixture: AnyLanguageModelFixtureAPI) async throws {
        let round = fixture.toolCallsResponse.replacingOccurrences(of: #""call_2""#, with: #""call_1""#)
        let transport = AnyLanguageModelFixtureTransport(responses: [round, fixture.finalResponse])
        let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: "https://fixture.invalid"), transport: transport)
        let executed = LockedValue<[String]>([])
        do {
            let answer = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [try AnyLanguageModelFixtureTool()]) { call in
                executed.withValue { $0.append(call.id) }
                return .success(.init(toolCallID: UUID(), toolName: call.toolName, output: call.arguments))
            }
            XCTFail("Раунд с повторным ID вернул ответ: \(answer)")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.invalidResponse))
        }
        XCTAssertEqual(executed.get(), [], "Ни один инструмент из раунда не должен выполниться")
        XCTAssertEqual(transport.requests.count, 1, "Допустим только первоначальный POST")
    }

    func testExactDecimalAndNumericLookingTextReachToolUnchanged() async throws {
        let schema = #"{"type":"object","properties":{"city":{"type":"string"},"samples":{"type":"array","items":{"type":"number"}}},"required":["city"],"additionalProperties":false}"#
        let tool = AnyLanguageModelFixtureTool(parameters: try JSONDecoder().decode(GenerationSchema.self, from: Data(schema.utf8)))
        for (type, api, baseURL) in fixtures {
            let quote = type == .anthropic ? "\"" : #"\""#
            let city = "\(quote)London\(quote)"
            let response = api.toolCallsResponse.replacingOccurrences(of: city, with: "\(city),\(quote)samples\(quote):[1.2300e-1,9007199254740992]")
                .replacingOccurrences(of: "Paris", with: "ID 1e-400")
            let transport = AnyLanguageModelFixtureTransport(responses: [response, api.finalResponse])
            let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: baseURL), transport: transport)
            let calls = LockedValue<[Valdis.JSONValue]>([])
            _ = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [tool]) { call in
                calls.withValue { $0.append(call.arguments) }
                return .success(.init(toolCallID: UUID(), toolName: call.toolName, output: .string("received")))
            }
            XCTAssertEqual(calls.get(), [.object(["city": .string("ID 1e-400")]),
                                         .object(["city": .string("London"), "samples": .array([.number(0.123), .number(9007199254740992)])])])
        }
    }

    func testNativeRegistrationPreservesNearbyPlacesArgumentConstraints() async throws {
        for (type, api, baseURL) in fixtures {
            let schema = try await advertisedSchema(NearbyPlacesTool.inputSchema, type: type, api: api, baseURL: baseURL)
            XCTAssertEqual(schema["type"], .string("object"))
            XCTAssertEqual(schema["required"], .array([.string("query")]))
            XCTAssertEqual(schema["additionalProperties"], .bool(false))
            let properties = try XCTUnwrap(schema["properties"]?.objectValue)
            XCTAssertEqual(properties["query"]?.objectValue?["type"], .string("string"))
            XCTAssertEqual(properties["category"]?.objectValue?["type"], .string("string"))
            XCTAssertEqual(properties["min_radius_meters"]?.objectValue?["type"], .string("number"))
            XCTAssertEqual(properties["max_radius_meters"]?.objectValue?["type"], .string("number"))
        }
    }

    // Characterizes the pinned SDK, not a policy allowing Valdis to narrow MCP schemas.
    func testPinnedSDKClosesAnExplicitlyOpenToolObject() async throws {
        let open: Valdis.JSONValue = .object(["type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(true)])
        for (type, api, baseURL) in fixtures {
            let schema = try await advertisedSchema(open, type: type, api: api, baseURL: baseURL)
            XCTAssertEqual(schema["additionalProperties"], .bool(false), "Revisit the MCP schema limitation when this changes for \(type)")
        }
    }

    private func advertisedSchema(_ input: Valdis.JSONValue, type: LlmAPIType, api: AnyLanguageModelFixtureAPI, baseURL: String) async throws -> [String: AnyLanguageModel.JSONValue] {
        let tool = AnyLanguageModelFixtureTool(parameters: try JSONDecoder().decode(GenerationSchema.self, from: input.encodedData()))
        let transport = AnyLanguageModelFixtureTransport(responses: [api.finalResponse])
        let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: baseURL), transport: transport)
        _ = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [tool]) { _ in
            throw AppError(code: .inference(.toolExecutionUnavailable))
        }
        let data = try XCTUnwrap(transport.requests.first?.body)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "\(type) tool request"; attachment.lifetime = .keepAlways
        add(attachment)
        let body = try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: data)
        let advertised = try XCTUnwrap(body.objectValue?["tools"]?.arrayValue?.first?.objectValue)
        let function = type == .completions ? advertised["function"]?.objectValue : advertised
        XCTAssertEqual(function?["name"], .string(tool.name))
        return try XCTUnwrap(function?[type == .anthropic ? "input_schema" : "parameters"]?.objectValue)
    }

    func testUnadvertisedToolIsNotExecutedOrContinued() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse])
        let capability = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: "https://fixture.invalid/v1"), transport: transport)
        do {
            _ = try await capability.respond(modelID: "fixture-model", to: prompt) { _ in
                XCTFail("The server cannot select an unadvertised tool")
                throw AppError(code: .inference(.invalidRequest))
            }
            XCTFail("An unsolicited call must fail the turn")
        } catch let error as AppError { XCTAssertEqual(error.code, .inference(.toolExecutionUnavailable)) }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testCompletionsLengthStopsBeforeToolExecution() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let round = api.toolCallsResponse.replacingOccurrences(of: #""finish_reason": "tool_calls""#, with: #""finish_reason": "length""#)
        let transport = AnyLanguageModelFixtureTransport(responses: [round, api.finalResponse])
        let capability = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: "https://fixture.invalid/v1"), transport: transport)
        let tool = try AnyLanguageModelFixtureTool()
        let calls = LockedValue<[String]>([])
        do {
            let answer = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [tool]) { call in
                calls.withValue { $0.append(call.id) }
                return .success(.init(toolCallID: UUID(), toolName: call.toolName, output: call.arguments))
            }
            XCTFail("Усечённый раунд вернул финальный ответ: \(answer)")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.invalidResponse))
        }
        XCTAssertEqual(calls.get(), [])
        XCTAssertEqual(tool.executions.get(), 0)
        XCTAssertEqual(transport.requests.count, 1, "Допустим только первоначальный POST")
    }

    func testCompletionsLengthPreservesTextOnlyAnswer() async throws {
        let response = AnyLanguageModelFixtureAPI.completions.finalResponse.replacingOccurrences(of: #""stop""#, with: #""length""#)
        let transport = AnyLanguageModelFixtureTransport(responses: [response])
        let capability = HttpLlmCapability(configuration: try .init(apiType: .completions, baseURL: "https://fixture.invalid/v1"), transport: transport)
        let answer = try await capability.respond(modelID: "fixture-model", to: prompt)
        XCTAssertEqual(answer, "Paris is warmer.")
    }

    func testAnthropicTokenLimitStopsBeforeToolExecution() async throws {
        try await checkAnthropicEmptyToolCall(truncated: true)
    }

    func testAnthropicCompletedToolUseAcceptsEmptyArguments() async throws {
        try await checkAnthropicEmptyToolCall(truncated: false)
    }

    private func checkAnthropicEmptyToolCall(truncated: Bool) async throws {
        let stopReason = truncated ? "max_tokens" : "tool_use"
        let round = #"{"id":"msg_tool","type":"message","role":"assistant","model":"fixture-model","content":[{"type":"tool_use","id":"call_1","name":"get_weather","input":{}}],"stop_reason":"\#(stopReason)","usage":{"input_tokens":20,"output_tokens":10}}"#
        let transport = AnyLanguageModelFixtureTransport(responses: [round, AnyLanguageModelFixtureAPI.anthropic.finalResponse])
        let capability = HttpLlmCapability(configuration: try .init(apiType: .anthropic, baseURL: "https://fixture.invalid/proxy"), transport: transport)
        let schema = #"{"type":"object","properties":{},"additionalProperties":false}"#
        let tool = AnyLanguageModelFixtureTool(parameters: try JSONDecoder().decode(GenerationSchema.self, from: Data(schema.utf8)))
        let calls = LockedValue<[ProviderToolCallPayload]>([])
        do {
            let answer = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [tool]) { call in
                calls.withValue { $0.append(call) }
                return .success(.init(toolCallID: UUID(), toolName: call.toolName, output: .string("Fixture forecast")))
            }
            if truncated { XCTFail("Усечённый раунд вернул финальный ответ: \(answer)") }
            else { XCTAssertEqual(answer, "Paris is warmer.") }
        } catch let error as AppError {
            if !truncated { throw error }
            XCTAssertEqual(error.code, .provider(.invalidResponse))
        }
        let executed = calls.get()
        XCTAssertEqual(executed.map(\.id), truncated ? [] : ["call_1"])
        if !truncated { XCTAssertEqual(executed.map(\.arguments), [.object([:])]) }
        XCTAssertEqual(transport.requests.count, truncated ? 1 : 2, "Число POST, включая первоначальный запрос")
    }

    func testIncompleteResponsesCannotReturnPartialTextOrExecuteTools() async throws {
        let api = AnyLanguageModelFixtureAPI.responses
        for fixture in [api.finalResponse, api.toolCallsResponse] {
            let response = fixture.replacingOccurrences(of: #""status":"completed""#, with: #""status":"incomplete""#)
                .replacingOccurrences(of: #""status": "completed""#, with: #""status": "incomplete""#)
            let transport = AnyLanguageModelFixtureTransport(responses: [response])
            let capability = HttpLlmCapability(configuration: try .init(apiType: .responses, baseURL: "https://fixture.invalid/v1"), transport: transport)
            do {
                _ = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [try AnyLanguageModelFixtureTool()]) { _ in
                    XCTFail("An incomplete round must not execute tools")
                    throw AppError(code: .inference(.invalidRequest))
                }
                XCTFail("An incomplete response must not produce a final answer")
            } catch let error as AppError { XCTAssertEqual(error.code, .provider(.invalidResponse)) }
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testReasoningOnlyAndEmptyFinalRoundNeverCompleteWithEarlierText() async throws {
        for (type, api, baseURL) in fixtures {
            let reasoning: String
            switch type {
            case .completions: reasoning = #"{"choices":[{"message":{"role":"assistant","reasoning_content":"thinking"}}]}"#
            case .responses: reasoning = #"{"output":[{"type":"reasoning","summary":[]}]}"#
            case .anthropic: reasoning = #"{"content":[{"type":"thinking","thinking":"thinking","signature":"sig"}]}"#
            }
            let empty = api.finalResponse.replacingOccurrences(of: "Paris is warmer.", with: "  ")
            let cases: [(String, AppErrorCode)] = [(reasoning, .provider(.thinkingWithoutFinalAnswer)), (empty, .provider(.emptyAssistantContent))]
            for (body, code) in cases {
                let transport = AnyLanguageModelFixtureTransport(responses: [api.toolCallsResponse, body])
                let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: baseURL), transport: transport)
                do {
                    _ = try await capability.respond(modelID: "fixture-model", to: prompt, tools: [try AnyLanguageModelFixtureTool()]) { call in
                        .success(.init(toolCallID: UUID(), toolName: call.toolName, output: .string("done")))
                    }
                    XCTFail("Tool-round text must not mask a missing final answer")
                } catch let error as AppError { XCTAssertEqual(error.code, code) }
                XCTAssertEqual(transport.requests.count, 2)
            }
        }
    }

    private var fixtures: [(LlmAPIType, AnyLanguageModelFixtureAPI, String)] {
        [
            (.completions, .completions, "https://fixture.invalid/proxy/v1"),
            (.responses, .responses, "https://fixture.invalid/proxy/v1"),
            (.anthropic, .anthropic, "https://fixture.invalid/proxy")
        ]
    }

    private func assertGeneration(
        _ apiType: LlmAPIType,
        fixture: AnyLanguageModelFixtureAPI,
        baseURL: String
    ) async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [fixture.finalResponse])
        let snapshot = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Fixture",
                                        baseURL: baseURL, keychainRef: "stored-ref", apiType: apiType)
        let factory = LlmCapabilityFactory.live(
            keychain: KeychainClient { $0 == "stored-ref" ? "Bearer fixture-key" : nil },
            httpTransport: transport, conversations: .testValue
        )
        let connection = try await factory.make(snapshot)
        let capability = try XCTUnwrap(connection.capability as? HttpLlmCapability)
        XCTAssertNil(connection.transport)
        let thinking: String
        switch apiType {
        case .completions: thinking = #""reasoning_effort":"high""#
        case .responses: thinking = #""reasoning":{"effort":"high"}"#
        case .anthropic: thinking = #""thinking":{"type":"enabled","budget_tokens":1024}"#
        }
        let extensions = Data("{\(thinking),\"custom\":{\"flag\":true,\"integer\":9007199254740993,\"list\":[null,1.5,\"x\"]}}".utf8)
        let result = try await capability.respond(
            modelID: "fixture-model", to: prompt,
            params: LLMParams(temperature: 0.25, maxOutputTokens: 2048), extensions: extensions
        )
        XCTAssertEqual(result, "Paris is warmer.")
        let requests = transport.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.http.path, fixture.requestPath)
        XCTAssertEqual(request.timeout, .seconds(600))
        let body = try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: XCTUnwrap(request.body))
        let object = try XCTUnwrap(body.objectValue)
        XCTAssertEqual(object["model"], .string("fixture-model"))
        XCTAssertEqual(object["temperature"], .double(0.25))
        let outputKey = apiType == .completions ? "max_completion_tokens" : apiType == .responses ? "max_output_tokens" : "max_tokens"
        XCTAssertEqual(object[outputKey], .int(2048))
        XCTAssertFalse(object["stream"]?.boolValue == true)
        XCTAssertEqual(object["custom"]?.objectValue?["flag"], .bool(true))
        XCTAssertEqual(object["custom"]?.objectValue?["integer"], .int(9_007_199_254_740_993))
        XCTAssertEqual(object["custom"]?.objectValue?["list"], .array([.null, .double(1.5), .string("x")]))
        switch apiType {
        case .completions, .responses:
            XCTAssertEqual(request.http.headerFields[.authorization], "Bearer fixture-key")
            XCTAssertNil(request.http.headerFields[HTTPField.Name("x-api-key")!])
        case .anthropic:
            XCTAssertNil(request.http.headerFields[.authorization])
            XCTAssertEqual(request.http.headerFields[HTTPField.Name("x-api-key")!], "fixture-key")
        }
        switch apiType {
        case .completions: XCTAssertEqual(object["reasoning_effort"], .string("high"))
        case .responses:
            XCTAssertEqual(object["reasoning"]?.objectValue?["effort"], .string("high"))
            XCTAssertEqual(object["store"], .bool(false))
            XCTAssertEqual(object["include"]?.arrayValue, [.string("reasoning.encrypted_content")])
        case .anthropic: XCTAssertEqual(object["thinking"]?.objectValue?["budget_tokens"], .int(1024))
        }
    }
}
