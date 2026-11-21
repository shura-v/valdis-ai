@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class LLMSelectionFeatureTests: XCTestCase {
    func testSessionInventoryPopulatesModelsAndValidatesSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: models[0],
            paramsJSON: Data(),
            updatedAt: Date()
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.models = []
            state.selectedModel = models[0]
            state.lastPersistedModel = models[0]
            state.isLoading = false
            state.isSelectionValid = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: inventory
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(.response(.modelsLoaded(instanceId, .init(models: inventory)))) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }
        await store.finish()
    }

    func testHttpInventoryNeedsExplicitModelSelection() async {
        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "",
                                        baseURL: "https://fixture.test/v1", apiType: .responses)
        let store = TestStore(initialState: LLMSelectionFeature.State(instanceId: provider.id, provider: provider)) {
            LLMSelectionFeature()
        }
        let inventory = [CapabilityInventoryItem.llmModel(id: "listed-first")]
        let session = SessionState(capability: .llm, provider: provider, phase: .connected, inventory: inventory)
        await store.send(.sessionStateUpdated(session)) { $0.sessionState = session }
        await store.receive(.response(.modelsLoaded(provider.id, .init(models: inventory)))) { $0.models = inventory }
        await store.receive(.validateSelection)
        await store.finish()
        XCTAssertNil(store.state.selectedModel)
        XCTAssertFalse(store.state.isSelectionValid)
    }

    func testEditingHttpEndpointKeepsModelAndDropsOldInventoryUntilNewSession() async {
        let old = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Work",
                                   baseURL: "https://fixture.test/v1", apiType: .completions)
        var edited = old
        edited.apiType = .responses
        let inventory = [CapabilityInventoryItem.llmModel(id: "saved")]
        let previous = SessionState(capability: .llm, provider: old, phase: .connected, inventory: inventory)
        let selection = RoleSelectionRecord(capability: .llm, instanceId: old.id, resourceID: "saved", paramsJSON: Data(), updatedAt: .now)
        let store = TestStore(initialState: LLMSelectionFeature.State(instanceId: old.id, provider: old,
            sessionState: previous, models: inventory, selectedModel: "saved", isSelectionValid: true, lastPersistedModel: "saved")) {
            LLMSelectionFeature()
        }
        await store.send(.capabilityEntryUpdated(.init(selection: selection, provider: edited, providers: [edited]))) {
            $0.provider = edited
            $0.models = []
        }
        await store.receive(.validateSelection)
        await store.send(.sessionStateUpdated(previous))

        let newModels = [CapabilityInventoryItem.llmModel(id: "other")]
        let session = SessionState(capability: .llm, provider: edited, phase: .connected, inventory: newModels)
        await store.send(.sessionStateUpdated(session)) { $0.sessionState = session }
        await store.receive(.response(.modelsLoaded(old.id, .init(models: newModels)))) {
            $0.models = newModels
            $0.missingPreviouslySelectedModel = "saved"
        }
        await store.receive(.validateSelection)

        var emptySession = session
        emptySession.inventory = []
        await store.send(.sessionStateUpdated(emptySession)) { $0.sessionState = emptySession }
        await store.receive(.response(.modelsLoaded(old.id, .init(models: [])))) { $0.models = [] }
        await store.receive(.validateSelection)
        await store.finish()
        XCTAssertEqual(store.state.selectedModel, "saved")
    }

    func testSelectModelPersistsSelection() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        let selectionRecorder = SelectionWriteRecorder()

        let store = TestStore(
            initialState: LLMSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                models: inventory,
                selectedModel: models[0],
                isLoading: false,
                isSelectionValid: true,
                lastPersistedModel: models[0]
            )
        ) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off

        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await selectionRecorder.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        await store.send(.selectModel(models[1])) { state in
            state.selectedModel = models[1]
            state.pendingSelection = models[1]
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(
            .response(
                .selectionPersisted(
                    instanceId,
                    .init(modelId: models[1])
                )
            )
        )
        XCTAssertEqual(store.state.selectedModel, models[1])
        XCTAssertEqual(store.state.lastPersistedModel, models[1])
        XCTAssertNil(store.state.pendingSelection)
        XCTAssertNil(store.state.missingPreviouslySelectedModel)

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .llm)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, models[1])
        XCTAssertEqual(write.params, .llm(store.state.params))
        XCTAssertFalse(write.clearParams)
    }

    func testAppleEntryForcesDefaultPromptTokens() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let params = LLMParams(maxPromptTokens: 8_192)
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: ProviderDefaults.LLM.Apple.defaultModelID,
            paramsJSON: params.toData() ?? Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )
        let expectedTokens = LLMSelectionFeature.sanitizeMaxPromptTokens(
            ProviderDefaults.LLM.Apple.maxPromptTokens
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isSelectionValid = true
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
            state.params = LLMParams(maxPromptTokens: expectedTokens)
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }
        XCTAssertFalse(store.state.showsPromptControls)
    }

    func testAppleLanguageMismatchMessageUsesSelectedModelMetadata() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )

        let state = LLMSelectionFeature.State(
            provider: provider,
            models: [
                .llmModel(
                    id: "apple-foundation",
                    metadata: .init(
                        supportedInputs: .unknown,
                        supportedLanguages: ["en"]
                    )
                )
            ],
            languageCode: "zh",
            selectedModel: "apple-foundation"
        )

        XCTAssertEqual(state.languageMismatchMessage, "Chinese is not supported for this model.")
    }

    func testAppleLanguageMismatchMessageIgnoresModelsWithoutLanguageMetadata() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )

        let state = LLMSelectionFeature.State(
            provider: provider,
            models: [
                .llmModel(id: "apple-foundation", metadata: .unknown)
            ],
            languageCode: "zh",
            selectedModel: "apple-foundation"
        )

        XCTAssertNil(state.languageMismatchMessage)
    }

    func testAppleSessionFailureStillSurfacesErrorWhenLanguageMismatchIsLocal() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let inventory = [
            CapabilityInventoryItem.llmModel(
                id: "apple-foundation",
                metadata: .init(
                    supportedInputs: .unknown,
                    supportedLanguages: ["en"]
                )
            )
        ]

        let store = TestStore(
            initialState: LLMSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                models: inventory,
                languageCode: "zh",
                selectedModel: "apple-foundation",
                isLoading: true
            )
        ) {
            LLMSelectionFeature()
        }
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .failed,
            failure: .init(reason: .networkLost, message: "Should be ignored", occurredAt: Date()),
            inventory: inventory
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(
            .response(
                .failed(
                    instanceId,
                    .init(message: "Should be ignored")
                )
            )
        ) { state in
            state.errorMessage = "Should be ignored"
            state.isLoading = false
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }

        XCTAssertEqual(store.state.languageMismatchMessage, "Chinese is not supported for this model.")
        XCTAssertEqual(store.state.errorMessage, "Should be ignored")
    }

    func testAppleSelectModelPersistsDefaultPromptTokens() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        let models = ["apple.default", "apple.alt"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        let expectedTokens = LLMSelectionFeature.sanitizeMaxPromptTokens(
            ProviderDefaults.LLM.Apple.maxPromptTokens
        )
        let selectionRecorder = SelectionWriteRecorder()

        var initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            models: inventory,
            selectedModel: models[0],
            isLoading: false,
            isSelectionValid: true,
            lastPersistedModel: models[0]
        )
        initialState.params = LLMParams(maxPromptTokens: expectedTokens)

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off

        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await selectionRecorder.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        await store.send(.selectModel(models[1])) { state in
            state.selectedModel = models[1]
            state.pendingSelection = models[1]
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(
            .response(
                .selectionPersisted(
                    instanceId,
                    .init(modelId: models[1])
                )
            )
        )
        XCTAssertEqual(store.state.selectedModel, models[1])
        XCTAssertEqual(store.state.lastPersistedModel, models[1])
        XCTAssertNil(store.state.pendingSelection)
        XCTAssertNil(store.state.missingPreviouslySelectedModel)

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .llm)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, models[1])
        XCTAssertEqual(write.params, .llm(LLMParams(maxPromptTokens: expectedTokens)))
        XCTAssertFalse(write.clearParams)
    }

    func testPromptTokensSliderPersistsParams() async throws {
        for output: Int? in [nil, 2_000] {
            try await assertTokenCommit(from: LLMParams(maxOutputTokens: output), update: .updateMaxPromptTokens(8_192),
                                        commit: .commitMaxPromptTokens, expected: LLMParams(maxPromptTokens: 8_000, maxOutputTokens: output))
        }
    }

    func testOutputTokensSliderPersistsParams() async throws {
        for prompt: Int? in [nil, 8_000] {
            try await assertTokenCommit(from: LLMParams(maxPromptTokens: prompt), update: .updateMaxOutputTokens(1_750),
                                        commit: .commitMaxOutputTokens, expected: LLMParams(maxPromptTokens: prompt, maxOutputTokens: 1_750))
        }
    }

    private func assertTokenCommit(from saved: LLMParams, update: LLMSelectionFeature.Action,
                                   commit: LLMSelectionFeature.Action, expected: LLMParams) async throws {
        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Work", baseURL: "https://work.test/v1")
        let record = RoleSelectionRecord(capability: .llm, instanceId: provider.id, resourceID: "llama",
                                         paramsJSON: try XCTUnwrap(saved.toData()), updatedAt: .now)
        let recorder = SelectionWriteRecorder()
        let store = TestStore(initialState: LLMSelectionFeature.State()) { LLMSelectionFeature() }
        store.dependencies.storageClient = .testNoop
        store.dependencies.storageClient.selections.apply = { await recorder.record($0) }
        await store.send(.capabilityEntryUpdated(.init(selection: record, provider: provider, providers: [provider]))) {
            $0.instanceId = provider.id
            $0.provider = provider
            $0.selectedModel = "llama"
            $0.lastPersistedModel = "llama"
            $0.isSelectionValid = true
            $0.params = saved
        }
        await store.receive(.validateSelection)
        await store.send(update) { $0.params = expected }
        await store.send(commit)
        await store.finish()

        let writes = await recorder.snapshot()
        XCTAssertEqual(writes.map(\.params), [.llm(expected)])
        XCTAssertEqual(writes.map(\.clearParams), [false])
    }

    func testTemperatureSliderPersistsParams() async throws {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: "ws://example.com",
            authKind: .none
        )
        let selectionRecorder = SelectionWriteRecorder()

        let store = TestStore(
            initialState: LLMSelectionFeature.State(
                instanceId: instanceId,
                provider: provider,
                selectedModel: "llama",
                isSelectionValid: true,
                lastPersistedModel: "llama"
            )
        ) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off

        store.dependencies.storageClient = StorageClient(
            selections: StorageSelectionClient(
                apply: { write in
                    await selectionRecorder.record(write)
                },
                snapshot: { _ in nil },
                observe: { _, _ in AsyncStream { $0.finish() } }
            ),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            lastResource: .init(snapshot: { _ in nil })
        )

        let expectedTemperature = 0.8
        await store.send(.updateTemperature(expectedTemperature)) { state in
            state.params.temperature = expectedTemperature
        }

        await store.send(.commitTemperature)
        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(
            write.params,
            .llm(LLMParams(temperature: expectedTemperature))
        )
        XCTAssertFalse(write.clearParams)
    }

    func testServerBackedShowsPromptControls() {
        var state = LLMSelectionFeature.State()
        state.provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Remote",
            baseURL: "ws://example.com",
            authKind: .none
        )

        XCTAssertTrue(state.showsPromptControls)
    }

    func testAppleHidesPromptControls() {
        var state = LLMSelectionFeature.State()
        state.provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )

        XCTAssertFalse(state.showsPromptControls)
    }

    func testCapabilityEntryAndSessionUpdates() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        var initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: nil,
            models: [.llmModel(id: "cached")],
            selectedModel: "cached",
            isLoading: false,
            isSelectionValid: true,
            lastPersistedModel: "cached"
        )
        initialState.missingPreviouslySelectedModel = nil

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }

        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let params = LLMParams(maxPromptTokens: 64)
        let paramsData = params.toData() ?? Data()
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama-3",
            paramsJSON: paramsData,
            updatedAt: Date(timeIntervalSince1970: 1_234)
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isSelectionValid = true
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection)
    }

    func testSessionInventoryHydratesModels() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }
        var initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            selectedModel: models[0],
            isSelectionValid: true,
            lastPersistedModel: models[0]
        )
        initialState.models = []

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let selection = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: models[0],
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: selection,
            provider: provider,
            providers: [provider]
        )
        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.selectedModel = models[0]
            state.lastPersistedModel = models[0]
            state.isSelectionValid = true
            state.isLoading = false
        }

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: inventory
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(
            .response(
                .modelsLoaded(
                    instanceId,
                    .init(models: inventory)
                )
            )
        ) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)
    }

    func testSessionInventoryReplayedWhenEntryArrivesLater() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let models = ["llama-3", "mixtral-8x7b"]
        let inventory = models.map { CapabilityInventoryItem.llmModel(id: $0) }

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: inventory
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: models[0],
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.models = []
            state.selectedModel = models[0]
            state.lastPersistedModel = models[0]
            state.isLoading = false
            state.isSelectionValid = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }

        await store.receive(
            .response(
                .modelsLoaded(
                    instanceId,
                    .init(models: inventory)
                )
            )
        ) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
        }

        await store.finish()
    }

    func testSessionFailureSurfacesErrorFromRefresh() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )

        let initialState = LLMSelectionFeature.State(
            instanceId: instanceId,
            provider: provider,
            selectedModel: "llama-3",
            isLoading: true,
            isSelectionValid: true,
            lastPersistedModel: "llama-3"
        )

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop
        store.dependencies.capabilitySessions = .noop

        let failure = SessionFailure(
            reason: .networkLost,
            message: "Handshake timed out.",
            occurredAt: Date()
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .failed,
            failure: failure
        )

        await store.send(.sessionStateUpdated(sessionState)) { state in
            state.sessionState = sessionState
        }

        await store.receive(
            .response(
                .failed(
                    instanceId,
                    .init(message: failure.displayMessage)
                )
            )
        ) { state in
            state.errorMessage = failure.displayMessage
            state.isLoading = false
        }

        await store.receive(.validateSelection) { state in
            state.isSelectionValid = true
        }
        XCTAssertEqual(store.state.selectedModel, initialState.lastPersistedModel)
    }

    func testRefreshModelsTriggersCapabilityUpdate() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama-3",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop

        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
        capabilityClient.refreshInventory = { capability in
            refreshCalls.withValue { $0.append(capability) }
        }
        store.dependencies.capabilitySessions = capabilityClient

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.models = []
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isLoading = false
            state.isSelectionValid = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection)

        let connectingState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connecting,
            failure: nil
        )
        await store.send(.sessionStateUpdated(connectingState)) { state in
            state.sessionState = connectingState
        }

        await store.send(.refreshModels(forceRefresh: true)) { state in
            state.errorMessage = nil
            state.isLoading = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))
        await store.receive(.response(.progress(instanceId, .init(isActive: false)))) { state in
            state.isLoading = false
        }

        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.llm])
    }

    func testRefreshModelsWhileConnectedWaitsForInventory() async {
        let instanceId = UUID()
        let provider = ProviderSnapshot(
            id: instanceId,
            capability: .llm,
            kind: .http,
            label: "Work",
            baseURL: "https://work.test/v1",
            authKind: .none
        )
        let record = RoleSelectionRecord(
            capability: .llm,
            instanceId: instanceId,
            resourceID: "llama-3",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        let entry = CapabilityStore.State.Entry(
            selection: record,
            provider: provider,
            providers: [provider]
        )

        let store = TestStore(initialState: LLMSelectionFeature.State()) {
            LLMSelectionFeature()
        }
        store.exhaustivity = .off
        store.dependencies.storageClient = .testNoop

        let refreshCalls = LockIsolated<[Capability]>([])
        var capabilityClient = CapabilitySessionsClient.noop
        capabilityClient.refreshInventory = { capability in
            refreshCalls.withValue { $0.append(capability) }
        }
        store.dependencies.capabilitySessions = capabilityClient

        await store.send(.capabilityEntryUpdated(entry)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.models = []
            state.selectedModel = record.resourceID
            state.lastPersistedModel = record.resourceID
            state.isLoading = false
            state.isSelectionValid = true
            state.errorMessage = nil
            state.missingPreviouslySelectedModel = nil
            state.pendingSelection = nil
        }

        await store.receive(.validateSelection)

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await store.send(.sessionStateUpdated(connectedState)) { state in
            state.sessionState = connectedState
            state.errorMessage = nil
        }

        await store.send(.refreshModels(forceRefresh: true)) { state in
            state.errorMessage = nil
            state.isLoading = true
        }

        await store.receive(.response(.progress(instanceId, .init(isActive: true))))

        var refreshedState = connectedState
        let inventory = [CapabilityInventoryItem.llmModel(id: "llama-4")]
        refreshedState.inventory = inventory

        await store.send(.sessionStateUpdated(refreshedState)) { state in
            state.sessionState = refreshedState
        }

        await store.receive(
            .response(
                .modelsLoaded(
                    instanceId,
                    .init(models: inventory)
                )
            )
        ) { state in
            state.models = inventory
            state.isLoading = false
            state.errorMessage = nil
        }

        await store.receive(.validateSelection)
        await store.finish()
        XCTAssertEqual(refreshCalls.value, [.llm])
    }
}

private actor SelectionWriteRecorder {
    private var writes: [StorageSelectionWrite] = []

    func record(_ write: StorageSelectionWrite) {
        writes.append(write)
    }

    func snapshot() -> [StorageSelectionWrite] {
        writes
    }
}
