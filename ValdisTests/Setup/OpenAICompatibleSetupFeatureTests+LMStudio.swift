@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
extension OpenAICompatibleSetupFeatureTests {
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

    func testSubmitPreservesLMStudioBaseURLPathWhenNotEndingWithV1() async {
        let instanceId = UUID()
        var initialState = OpenAICompatibleSetupFeature.State()
        initialState.instanceId = instanceId
        initialState.providerKind = .openAICompatible
        initialState.openAICompatibleKind = "lmstudio"
        initialState.baseURL = "http://localhost:1234/v1/custom"

        let store = TestStore(initialState: initialState) {
            OpenAICompatibleSetupFeature()
        } withDependencies: {
            let currentBaseURL = LockIsolated("http://localhost:1234/v1/custom")
            var storage = StorageClient.testNoop
            storage.providerInstances.snapshot = { _ in
                ProviderSnapshot(
                    id: instanceId,
                    capability: .llm,
                    kind: .openAICompatible,
                    label: "LM Studio",
                    baseURL: currentBaseURL.value,
                    authKind: .none,
                    keychainRef: "",
                    params: .init(openAICompatibleKind: "lmstudio")
                )
            }
            storage.providerInstances.edit = { edit in
                XCTAssertEqual(edit.baseURL, "http://localhost:1234/v1/custom")
                if let baseURL = edit.baseURL {
                    currentBaseURL.withValue { $0 = baseURL }
                }
                return instanceId
            }
            storage.selections.snapshot = { _ in nil }
            storage.selections.apply = { _ in }
            $0.storageClient = storage
            $0.secretsClient.hasSecret = { _ in false }
            $0.capabilitySessions.refreshInventory = { _ in }
        }

        await store.send(.submit) { state in
            state.isSubmitting = true
            state.baseURL = "http://localhost:1234/v1/custom"
        }
        await store.receive(.response(.providerReady(.init(
            instanceId: instanceId,
            providerKind: .openAICompatible,
            baseURL: "http://localhost:1234/v1/custom",
            keychainRef: "",
            hasStoredSecret: false,
            authKind: .none,
            openAICompatibleKind: "lmstudio",
            maxPromptTokens: 8_000
        )))) { state in
            state.isSubmitting = false
            state.baseURL = "http://localhost:1234/v1/custom"
            state.maxPromptTokens = 8_000
        }
    }

    func testLoadInitialStripsOnlyTrailingV1ForLMStudio() async {
        let instanceId = UUID()
        let payload = OpenAICompatibleSetupFeature.InitialPayload(
            instanceId: instanceId,
            providerKind: .openAICompatible,
            baseURL: "http://localhost:1234/custom/v1/",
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
            state.baseURL = "http://localhost:1234/custom"
            state.maxPromptTokens = 8_000
        }
    }
}
