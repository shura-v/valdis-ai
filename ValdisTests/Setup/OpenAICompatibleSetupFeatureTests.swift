@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class OpenAICompatibleSetupFeatureTests: XCTestCase {
    func testLoadInitialUsesPayloadBaseURLForLMStudio() async {
        let instanceId = UUID()
        let payload = OpenAICompatibleSetupFeature.InitialPayload(
            instanceId: instanceId,
            providerKind: .openAICompatible,
            baseURL: "http://localhost:1234/v1/custom",
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .bearer,
            openAICompatibleKind: "lmstudio",
            maxPromptTokens: 8_000
        )

        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.providerKind = .openAICompatible
            state.openAICompatibleKind = "lmstudio"
            state.baseURL = "http://localhost:1234/v1/custom"
            state.maxPromptTokens = 8_000
        }
    }

    func testLoadInitialFallsBackToConfigBaseURLWhenPayloadEmpty() async {
        let instanceId = UUID()
        let payload = OpenAICompatibleSetupFeature.InitialPayload(
            instanceId: instanceId,
            providerKind: .openAICompatible,
            baseURL: "",
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .bearer,
            openAICompatibleKind: "lmstudio",
            maxPromptTokens: 8_000
        )

        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.providerKind = .openAICompatible
            state.openAICompatibleKind = "lmstudio"
            state.baseURL = ProviderDefaults.LLM.OpenAICompatible.lmStudioBaseURL
            state.maxPromptTokens = 8_000
        }
    }

    func testSetBaseURLUpdatesState() async {
        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.setBaseURL("localhost:1234/v1")) { state in
            state.baseURL = "localhost:1234/v1"
        }
    }
}
