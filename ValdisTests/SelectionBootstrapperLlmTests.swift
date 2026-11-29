import XCTest
@testable import Valdis

final class SelectionBootstrapperLlmTests: XCTestCase {
    func testFreshInstallOffersBuiltInProvidersWithoutSelectingAnLLM() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)

        await bootstrapper.bootstrapSelectionsIfNeeded()
        await bootstrapper.bootstrapSelectionsIfNeeded()

        let providers = await storage.providerInstances.list(capability: .llm)
        let selection = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertEqual(providers.count, 2)
        XCTAssertEqual(Set(providers.map(\.kind)), [.apple, .serverBacked])
        XCTAssertNil(selection)

        let apple = try XCTUnwrap(providers.first { $0.kind == .apple })
        let resource = await storage.lastResource.snapshot(instanceId: apple.id)
        let params = try XCTUnwrap(resource?.decodeParams(LLMParams.self))
        XCTAssertEqual(params.maxPromptTokens, ProviderDefaults.LLM.Apple.maxPromptTokens)
        XCTAssertEqual(params.maxOutputTokens, LLMParams.defaultMaxOutputTokens)
    }

    func testBootstrapPreservesExplicitHTTPChoiceAndDoesNotReplaceItAfterDelete() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)
        for alias in ["first", "second"] {
            try await storage.httpConnections.save(.init(id: nil, alias: alias, apiType: .responses,
                                                         baseURL: "https://\(alias).invalid/v1", credential: .unchanged))
        }
        let connections = try await storage.httpConnections.list()
        let chosen = try XCTUnwrap(connections.first { $0.alias == "second" })
        let other = try XCTUnwrap(connections.first { $0.alias == "first" })
        await storage.applySelection(capability: .llm, providerKind: .http, instanceId: chosen.id, resourceID: "explicit-model")

        await bootstrapper.bootstrapSelectionsIfNeeded()
        let selected = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertEqual(selected?.instanceId, chosen.id)
        XCTAssertEqual(selected?.resourceID, "explicit-model")

        try await storage.httpConnections.delete(chosen.id)
        await bootstrapper.bootstrapSelectionsIfNeeded()
        let remaining = try await storage.httpConnections.list()
        let selectionAfterDeletion = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertEqual(remaining, [other])
        XCTAssertNil(selectionAfterDeletion)
    }
}
