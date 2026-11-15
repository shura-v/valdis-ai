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
                let result = try await capability.respond(modelID: "fixture-model", transcript: history)
                XCTAssertEqual(result.content, "Paris is warmer.")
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
                    _ = try await capability.respond(modelID: "fixture-model", transcript: history, extensions: Data(payload.utf8))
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
                    _ = try await capability.respond(modelID: "fixture-model", transcript: history)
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
                _ = try await capability.respond(modelID: "fixture-model", transcript: history)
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
                    _ = try await capability.respond(modelID: "fixture-model", transcript: history)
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
                _ = try await capability.respond(modelID: modelID, transcript: history, params: params)
                XCTFail("Invalid model or parameters must fail before HTTP")
            } catch {
                XCTAssertEqual((error as? AppError)?.code, .inference(.invalidRequest))
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    private var history: Transcript {
        Transcript(entries: [.prompt(.init(segments: [.text(.init(content: "Compare both cities."))]))])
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
        let configuration = try HttpLlmCapability.Configuration(apiType: apiType, baseURL: baseURL, keychainRef: "fixture-key")
        let capability = HttpLlmCapability(
            configuration: configuration, keychain: KeychainClient { _ in "Bearer fixture-key" }, transport: transport
        )
        let thinking: String
        switch apiType {
        case .completions: thinking = #""reasoning_effort":"high""#
        case .responses: thinking = #""reasoning":{"effort":"high"}"#
        case .anthropic: thinking = #""thinking":{"type":"enabled","budget_tokens":1024}"#
        }
        let extensions = Data("{\(thinking),\"custom\":{\"flag\":true,\"integer\":9007199254740993,\"list\":[null,1.5,\"x\"]}}".utf8)
        let result = try await capability.respond(
            modelID: "fixture-model", transcript: history,
            params: LLMParams(temperature: 0.25, maxOutputTokens: 2048), extensions: extensions
        )
        XCTAssertEqual(result.content, "Paris is warmer.")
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
        case .responses: XCTAssertEqual(object["reasoning"]?.objectValue?["effort"], .string("high"))
        case .anthropic: XCTAssertEqual(object["thinking"]?.objectValue?["budget_tokens"], .int(1024))
        }
    }
}
