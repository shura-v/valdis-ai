import AnyLanguageModel
import Foundation
import HTTPTypes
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

    private func assertGeneration(
        _ apiType: LlmAPIType,
        fixture: AnyLanguageModelFixtureAPI,
        baseURL: String
    ) async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [fixture.finalResponse])
        let configuration = try HttpLlmCapability.Configuration(apiType: apiType, baseURL: baseURL)
        let capability = HttpLlmCapability(configuration: configuration)
        let model = try capability.languageModel(modelID: "fixture-model", apiKey: "fixture-key", transport: transport)
        let session = LanguageModelSession(model: model, transcript: Transcript(entries: [
            .prompt(.init(segments: [.text(.init(content: "Compare both cities."))]))
        ]))
        let result = try await model.respond(
            within: session,
            to: Prompt("MUST_NOT_BE_APPENDED"),
            generating: String.self,
            includeSchemaInPrompt: false,
            options: fixture.options
        )
        XCTAssertEqual(result.content, "Paris is warmer.")
        let requests = transport.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.http.path, fixture.requestPath)
        let body = try JSONDecoder().decode(AnyLanguageModel.JSONValue.self, from: XCTUnwrap(request.body))
        XCTAssertEqual(body.objectValue?["model"], .string("fixture-model"))
        XCTAssertFalse(body.objectValue?["stream"]?.boolValue == true)
    }
}
