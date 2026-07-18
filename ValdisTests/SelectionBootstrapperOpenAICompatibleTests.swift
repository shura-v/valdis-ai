import XCTest
@testable import Valdis
import OpenAI

final class SelectionBootstrapperOpenAICompatibleTests: XCTestCase {
    func testSeedsDefaultOpenAICompatibleProviders() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let openAICompatible = await storage.providerInstances.list(
            capability: .llm,
            providerKind: .openAICompatible
        )
        let kinds = Set(
            openAICompatible.compactMap { $0.params.openAICompatibleKind?.lowercased() }
        )

        XCTAssertTrue(kinds.contains("openai"))
        XCTAssertTrue(kinds.contains("openai-compatible"))
        XCTAssertTrue(kinds.contains("openrouter"))
        XCTAssertTrue(kinds.contains("deepseek"))
        XCTAssertTrue(kinds.contains("grok"))
        XCTAssertTrue(kinds.contains("lmstudio"))

        let openAICompatibleProvider = openAICompatible.first {
            $0.params.openAICompatibleKind?.lowercased() == "openai-compatible"
        }
        XCTAssertEqual(openAICompatibleProvider?.baseURL, ProviderDefaults.LLM.OpenAICompatible.customBaseURL)
        XCTAssertEqual(openAICompatibleProvider?.authKind, AuthKind.none)

        let deepSeek = openAICompatible.first { $0.params.openAICompatibleKind?.lowercased() == "deepseek" }
        XCTAssertEqual(deepSeek?.baseURL, ProviderDefaults.LLM.OpenAICompatible.deepSeekBaseURL)
        XCTAssertEqual(deepSeek?.authKind, .bearer)

        let grok = openAICompatible.first { $0.params.openAICompatibleKind?.lowercased() == "grok" }
        XCTAssertEqual(grok?.baseURL, ProviderDefaults.LLM.OpenAICompatible.grokBaseURL)
        XCTAssertEqual(grok?.authKind, .bearer)

        let lmStudio = openAICompatible.first { $0.params.openAICompatibleKind?.lowercased() == "lmstudio" }
        XCTAssertEqual(lmStudio?.baseURL, ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL)
        XCTAssertEqual(lmStudio?.authKind, .bearer)
    }

    func testProductionAppStoreBuildSeedsOnlyLMStudio() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(
            storage: storage,
            isCloudProviderBootstrapEnabled: { false }
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let openAICompatible = await storage.providerInstances.list(
            capability: .llm,
            providerKind: .openAICompatible
        )
        let kinds = Set(
            openAICompatible.compactMap { $0.params.openAICompatibleKind?.lowercased() }
        )

        XCTAssertEqual(kinds, ["lmstudio"])

        let anthropicProviders = await storage.providerInstances.list(
            capability: .llm,
            providerKind: .anthropic
        )
        XCTAssertTrue(anthropicProviders.isEmpty)
    }

    func testParsingOptionsForOpenAICompatibleProviders() {
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "openai"), [])
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "openai-compatible"), .relaxed)
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "openrouter"), .relaxed)
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "deepseek"), .relaxed)
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "grok"), .relaxed)
        XCTAssertEqual(OpenAICompatibleLlmCapability.parsingOptions(for: "lmstudio"), .relaxed)
    }

    func testAnthropicSeedCreated() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let anthropicProviders = await storage.providerInstances.list(
            capability: .llm,
            providerKind: .anthropic
        )

        XCTAssertEqual(anthropicProviders.count, 1)
        let snapshot = try XCTUnwrap(anthropicProviders.first)
        XCTAssertEqual(snapshot.baseURL, ProviderDefaults.LLM.Anthropic.baseURL)
        XCTAssertEqual(snapshot.authKind, .bearer)
    }

    func testDefaultsLlmSelectionToOllamaOutsideProductionAppStoreBuild() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(
            storage: storage,
            isCloudProviderBootstrapEnabled: { true }
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let selection = await storage.roleSelection.snapshot(capability: .llm)
        let instanceID = try XCTUnwrap(selection?.instanceId)
        let snapshot = await storage.providerInstances.snapshot(id: instanceID)
        let instance = try XCTUnwrap(snapshot)

        XCTAssertEqual(instance.kind, .ollama)
        XCTAssertEqual(selection?.capability, .llm)
        XCTAssertEqual(
            LLMParams.from(data: selection?.paramsJSON)?.maxPromptTokens,
            ProviderDefaults.LLM.Ollama.maxPromptTokens
        )
    }

    func testDefaultsLlmSelectionToAppleInProductionAppStoreBuild() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(
            storage: storage,
            isCloudProviderBootstrapEnabled: { false },
            canPreferAppleFoundationDefaultOnMac: { true }
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let selection = await storage.roleSelection.snapshot(capability: .llm)
        let instanceID = try XCTUnwrap(selection?.instanceId)
        let snapshot = await storage.providerInstances.snapshot(id: instanceID)
        let instance = try XCTUnwrap(snapshot)

        XCTAssertEqual(instance.kind, .apple)
        XCTAssertEqual(selection?.capability, .llm)
        XCTAssertEqual(
            LLMParams.from(data: selection?.paramsJSON)?.maxPromptTokens,
            ProviderDefaults.LLM.Apple.maxPromptTokens
        )
    }

    func testProductionAppStoreBuildFallsBackToOllamaWhenAppleFoundationUnavailable() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(
            storage: storage,
            isCloudProviderBootstrapEnabled: { false },
            canPreferAppleFoundationDefaultOnMac: { false }
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let selection = await storage.roleSelection.snapshot(capability: .llm)
        let instanceID = try XCTUnwrap(selection?.instanceId)
        let snapshot = await storage.providerInstances.snapshot(id: instanceID)
        let instance = try XCTUnwrap(snapshot)

        XCTAssertEqual(instance.kind, .ollama)
        XCTAssertEqual(selection?.capability, .llm)
        XCTAssertEqual(
            LLMParams.from(data: selection?.paramsJSON)?.maxPromptTokens,
            ProviderDefaults.LLM.Ollama.maxPromptTokens
        )
    }
}
