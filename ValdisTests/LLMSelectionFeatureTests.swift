import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class LLMSelectionFeatureTests: XCTestCase {
    func testRefreshCancelsInFlightRequest() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: instanceId, kind: .ollama)
        let callCounter = CallCounter()
        let cancellationRecorder = CancellationRecorder()

        var initialState = LLMSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.provider = provider
        initialState.selectedModel = "existing"
        initialState.lastPersistedModel = "existing"

        let store = TestStore(initialState: initialState) {
            LLMSelectionFeature()
        } withDependencies: { dependencies in
            dependencies.workflowSessions.resolveLLM = { _ in
                let call = await callCounter.next()
                return WorkflowLLMSession(
                    listModels: {
                        if call == 1 {
                            return try await withTaskCancellationHandler {
                                try await Task.sleep(nanoseconds: 1_000_000_000)
                                XCTFail("First listModels call should be cancelled")
                                return []
                            } onCancel: {
                                Task { await cancellationRecorder.increment() }
                            }
                        } else {
                            return ["second-model"]
                        }
                    },
                    probeConnection: {}
                )
            }
            dependencies.workflowStorage = .testNoop
        }

        await store.send(.refreshModels(forceRefresh: false)) {
            $0.isLoading = true
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isLoading = true
            $0.isSelectionValid = false
            $0.errorMessage = nil
        }

        await store.send(.refreshModels(forceRefresh: true)) {
            $0.isLoading = true
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isLoading = false
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isLoading = true
            $0.isSelectionValid = false
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.llmModelsListed(instanceId: instanceId, models: ["second-model"]))) {
            $0.models = ["second-model"]
            $0.isLoading = false
            $0.errorMessage = nil
            $0.missingPreviouslySelectedModel = "existing"
        }

        await store.receive(.validateSelection) {
            $0.isSelectionValid = true
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isLoading = false
        }

        await store.finish()

        let cancellations = await cancellationRecorder.value()
        XCTAssertEqual(cancellations, 1)
    }
}
