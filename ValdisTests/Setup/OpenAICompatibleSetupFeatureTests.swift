@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class OpenAICompatibleSetupFeatureTests: XCTestCase {
    func testSetBaseURLUpdatesState() async {
        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.setBaseURL("localhost:1234/v1")) { state in
            state.baseURL = "localhost:1234/v1"
        }
    }

    func testLoadInitialUsesPayloadBaseURLForOpenAICompatible() async {
        let payload = OpenAICompatibleSetupFeature.InitialPayload(
            instanceId: UUID(),
            providerKind: .openAICompatible,
            baseURL: "http://localhost:8080/v1",
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .bearer,
            openAICompatibleKind: "openai-compatible",
            maxPromptTokens: 8_192
        )
        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = payload.instanceId
            state.providerKind = .openAICompatible
            state.openAICompatibleKind = "openai-compatible"
            state.baseURL = "http://localhost:8080/v1"
            state.maxPromptTokens = 8_000
        }
    }

    func testOpenAICompatibleUsesEditableBaseURL() {
        var state = OpenAICompatibleSetupFeature.State()
        state.openAICompatibleKind = "openai-compatible"

        XCTAssertTrue(state.usesEditableBaseURL)
    }

    func testOpenAICompatibleUsesOptionalBearer() {
        var state = OpenAICompatibleSetupFeature.State()
        state.openAICompatibleKind = "openai-compatible"

        XCTAssertTrue(state.usesOptionalBearer)
    }

    func testUseDefaultURLForOpenAICompatible() async {
        var initialState = OpenAICompatibleSetupFeature.State()
        initialState.openAICompatibleKind = "openai-compatible"
        initialState.baseURL = "http://localhost:9999/v1"
        let store = TestStore(initialState: initialState) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.useDefaultURL) { state in
            state.baseURL = ProviderDefaults.LLM.OpenAICompatible.customBaseURL
        }
    }

    func testUseDefaultURLForLMStudio() async {
        var initialState = OpenAICompatibleSetupFeature.State()
        initialState.openAICompatibleKind = "lmstudio"
        initialState.baseURL = "http://localhost:9999"
        let store = TestStore(initialState: initialState) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.useDefaultURL) { state in
            state.baseURL = ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL
        }
    }
}
