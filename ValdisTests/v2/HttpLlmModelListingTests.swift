import Foundation
import HTTPTypes
import XCTest
@testable import Valdis

final class HttpLlmModelListingTests: XCTestCase {
    func testBothOpenAIAPIsReturnServerOrderAndUnmodifiedIDsWithoutProbes() async throws {
        let json = #"{"object":"list","data":[{"id":"local/odd:Q4","owned_by":"other","capabilities":{"image_input":{"supported":true}}},{"id":"gpt-4o","owned_by":"openai"}]}"#
        for type in [LlmAPIType.completions, .responses] {
            let transport = AnyLanguageModelFixtureTransport(responses: [json])
            let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: "https://fixture.invalid/proxy/v1/"), transport: transport)
            let models = try await capability.listModels(.init(requestID: UUID()))
            XCTAssertEqual(models, [LlmModel(id: "local/odd:Q4"), LlmModel(id: "gpt-4o")])
            XCTAssertEqual(transport.requests.map(\.http.path), ["/proxy/v1/models"])
            let request = try XCTUnwrap(transport.requests.first)
            XCTAssertEqual(request.http.method, .get)
            XCTAssertNil(request.http.headerFields[.authorization])
            XCTAssertNil(request.http.headerFields[HTTPField.Name("x-api-key")!])
            XCTAssertNil(request.body)
        }
    }

    func testAnthropicFollowsCursorAndUsesOnlyDocumentedModalityMetadata() async throws {
        let transport = AnyLanguageModelFixtureTransport(responses: [
            #"{"data":[{"id":"x/y","display_name":"First","capabilities":{"image_input":{"supported":true},"server_tools":{"supported":true}}}],"has_more":true,"last_id":"x/y&z"}"#,
            #"{"data":[{"id":"next","capabilities":{"image_input":{"supported":false}}},{"id":"last"}],"has_more":false}"#
        ])
        let capability = HttpLlmCapability(configuration: try .init(apiType: .anthropic, baseURL: "https://fixture.invalid/proxy/", keychainRef: "fixture"), keychain: .init { _ in "fixture-key" }, transport: transport)
        let models = try await capability.listModels(.init(requestID: UUID()))
        XCTAssertEqual(models, [
            .init(id: "x/y", displayName: "First", supportedInputs: .init(image: .supported)),
            .init(id: "next", supportedInputs: .init(image: .unsupported)), .init(id: "last")
        ])
        let paths = transport.requests.compactMap(\.http.path)
        XCTAssertEqual(paths.first, "/proxy/v1/models")
        XCTAssertEqual(paths.count, 2)
        let second = try XCTUnwrap(URLComponents(string: try XCTUnwrap(paths.last)))
        XCTAssertEqual(second.path, "/proxy/v1/models")
        XCTAssertEqual(second.queryItems, [URLQueryItem(name: "after_id", value: "x/y&z")])
        for request in transport.requests {
            XCTAssertEqual(request.http.method, .get)
            XCTAssertEqual(request.http.headerFields[HTTPField.Name("anthropic-version")!], "2023-06-01")
            XCTAssertEqual(request.http.headerFields[HTTPField.Name("x-api-key")!], "fixture-key")
            XCTAssertNil(request.http.headerFields[.authorization])
        }
    }

    func testMalformedListingAndBrokenPaginationFailWithoutReturningPartialResults() async throws {
        let first = #"{"data":[{"id":"one"}],"has_more":true,"last_id":"one"}"#
        let cases: [(LlmAPIType, [String])] = [
            (.completions, [#"{"models":[{"id":"native"}]}"#]), (.responses, [#"{"data":[{"id":" "}]}"#]),
            (.anthropic, [first, "not-json"]), (.anthropic, [first, first]),
            (.anthropic, [#"{"data":[{"id":"one"}],"has_more":true}"#])
        ]
        for (type, pages) in cases {
            let transport = AnyLanguageModelFixtureTransport(responses: pages)
            let capability = HttpLlmCapability(configuration: try .init(apiType: type, baseURL: "https://fixture.invalid/prefix"), transport: transport)
            do {
                _ = try await capability.listModels(.init(requestID: UUID()))
                XCTFail("Expected invalid model list for \(type)")
            } catch let error as AppError {
                XCTAssertEqual(error.code, .provider(.invalidResponse))
            }
            XCTAssertEqual(transport.requests.count, pages.count)
        }
    }

    func testUnavailableListingLeavesStoredModelSelectedAndReportsFailure() async throws {
        let error = try await listingFailure(.responses, transport: .init(responses: ["Not found"], status: .notFound), paths: ["/prefix/v1/models"])
        XCTAssertEqual(error.details?.entries["http_status"], "404")
    }

    func testTrailingCommaInFirstPageFailsWithoutChangingSelection() async throws {
        let page = #"{"data":[{"id":"unexpected"},]}"#
        let error = try await listingFailure(.completions, transport: .init(responses: [page]), paths: ["/prefix/v1/models"])
        XCTAssertEqual(error.code, .provider(.invalidResponse))
    }

    func testTrailingCommaInSecondAnthropicPageDiscardsFirstPageAndKeepsSelection() async throws {
        let pages = [#"{"data":[{"id":"one"}],"has_more":true,"last_id":"one"}"#, #"{"data":[{"id":"two"}],"has_more":false,}"#]
        let error = try await listingFailure(.anthropic, transport: .init(responses: pages), paths: ["/prefix/v1/models", "/prefix/v1/models?after_id=one"])
        XCTAssertEqual(error.code, .provider(.invalidResponse))
    }

    private func listingFailure(_ type: LlmAPIType, transport: AnyLanguageModelFixtureTransport, paths: [String]) async throws -> AppError {
        let storage = try Storage.makeInMemoryTestStorage()
        let baseURL = type == .anthropic ? "https://fixture.invalid/prefix" : "https://fixture.invalid/prefix/v1"
        try await storage.httpConnections.save(.init(id: nil, alias: "Fixture", apiType: type, baseURL: baseURL, credential: .unchanged))
        let connections = try await storage.httpConnections.list()
        let instance = try XCTUnwrap(connections.first?.id)
        await storage.roleSelection.apply(capability: .llm, instanceId: instance, resourceID: "keep/this:model")
        let saved = await storage.roleSelection.snapshot(capability: .llm)
        let record = try XCTUnwrap(saved)
        let client = StorageClient.live(storage: storage)
        let state = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(
            sessionRegistry: state, llmFactory: .live(httpTransport: transport, conversations: .testValue),
            sttFactory: .unsupported, ttsFactory: .unsupported, policy: .init(periodicProbeInterval: nil),
            providerInstances: client.providerInstances, storageSelections: client.selections
        )
        try await registry.applySelectionRecord(record, capability: .llm)
        let finished = await awaitState(state, capability: .llm) { $0.phase == .failed || $0.phase == .connected }
        XCTAssertTrue(finished)
        let result = await state.currentState(for: .llm)
        XCTAssertEqual(result.phase, .failed)
        XCTAssertTrue(result.inventory.isEmpty)
        let selected = await registry.currentSelectionRecord(for: .llm)
        let persisted = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertEqual(selected, record)
        XCTAssertEqual(persisted, record)
        XCTAssertEqual(transport.requests.compactMap(\.http.path), paths)
        return try XCTUnwrap(result.failure?.appError)
    }
}
