import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testUICatalogAppendsMCPToolsAfterLocalTools() async throws {
        let tools = try await startResponseTools(source: .ui)

        XCTAssertEqual(tools.map(\.name), ["weather", "docs__search"])
    }

    func testRealtimeCatalogIncludesMCPToolsOnlyWithServerTools() async throws {
        let clientTool = makeMCPToolsDefinition(name: "calendar")

        let withServerTools = try await startResponseTools(
            source: .realtime,
            clientTools: [clientTool],
            useServerTools: true
        )
        let withoutServerTools = try await startResponseTools(
            source: .realtime,
            clientTools: [clientTool],
            useServerTools: false
        )

        XCTAssertEqual(withServerTools.map(\.name), ["calendar", "weather", "docs__search"])
        XCTAssertEqual(withoutServerTools.map(\.name), ["calendar"])
    }

    func testRealtimeClientToolWinsOverMCPToolWithSameName() async throws {
        let clientTool = makeMCPToolsDefinition(name: "docs__search", description: "client")

        let tools = try await startResponseTools(
            source: .realtime,
            clientTools: [clientTool],
            useServerTools: true
        )

        XCTAssertEqual(tools.map(\.name), ["docs__search", "weather"])
        XCTAssertEqual(tools.first?.description, "client")
    }

    /// Starts one response with a local `weather` tool and an MCP `docs__search` tool, and
    /// returns the tool catalog the runner received.
    private func startResponseTools(
        source: LocalMessageSource,
        clientTools: [ToolDefinitionDTO] = [],
        useServerTools: Bool = false
    ) async throws -> [ToolDefinitionDTO] {
        let storage = try Valdis.Storage.makeInMemoryTestStorage()
        let runner = InferenceRunnerStub()
        let session = makeSessionState(provider: makeProviderSnapshot())
        let defaults = UserDefaultsService(suiteName: "LocalMessageFacetTests.mcpTools.\(UUID().uuidString)")
        defaults.set(["weather"], forKey: .enabledLocalTools)
        let localTool = makeMCPToolsDefinition(name: "weather")
        let mcpTool = makeMCPToolsDefinition(name: "docs__search")
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations,
            messageRepo: storage.messages,
            inferenceRunner: runner,
            eventEmitter: TestEventEmitter(),
            runtimeStore: ConversationRuntimeStore(),
            dateProvider: DateProvider(now: { localFacetFixedDate }),
            inferenceSessions: makeInferenceSessionsStub(session: session),
            toolCatalog: ClientToolCatalogClient(
                snapshot: { _, _ in [localTool] },
                observeChanges: { AsyncStream { $0.finish() } }
            ),
            mcpToolCatalog: .test(advertisedTools: { [mcpTool] }),
            defaults: defaults
        )

        let conversationID = UUID()
        let messageID = UUID()
        try await facet.ingest(
            LocalMessageRequest(
                session: session,
                conversationID: conversationID,
                items: [.init(text: "Hello", id: messageID)],
                model: nil,
                params: nil,
                source: source
            )
        )
        try await facet.startResponse(
            LocalMessageRequest(
                session: session,
                conversationID: conversationID,
                items: [],
                model: "llama",
                params: nil,
                source: source,
                replyTo: messageID,
                requestID: UUID(),
                responseID: UUID(),
                tools: clientTools,
                useServerTools: useServerTools
            )
        )

        let recorded = await runner.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        return recorded.first?.tools ?? []
    }
}

private func makeMCPToolsDefinition(name: String, description: String = "") -> ToolDefinitionDTO {
    ToolDefinitionDTO(
        id: name,
        name: name,
        display_name: name,
        description: description,
        input_schema: .object(["type": .string("object")]),
        enabled: true
    )
}
