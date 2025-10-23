import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class WhisperSelectionFeatureTests: XCTestCase {
    func testRefreshModelSupportCancelsInFlightRequest() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: instanceId, kind: .whisper)
        let callCounter = CallCounter()
        let cancellationRecorder = CancellationRecorder()

        var initialState = WhisperSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.provider = provider
        initialState.modelSupport = .empty
        initialState.isLoadingSupport = false
        initialState.pendingAutoApplyDefault = false

        let support = STTModelSupport(defaultModel: "model-b", supportedModels: ["model-a", "model-b"])

        let store = TestStore(initialState: initialState) {
            WhisperSelectionFeature()
        } withDependencies: { dependencies in
            dependencies.workflowSessions.resolveSTT = { _ in
                let call = await callCounter.next()
                return WorkflowSTTSession(
                    loadModelSupport: {
                        if call == 1 {
                            return try await withTaskCancellationHandler {
                                try await Task.sleep(nanoseconds: 1_000_000_000)
                                XCTFail("First loadModelSupport call should be cancelled")
                                return support
                            } onCancel: {
                                Task { await cancellationRecorder.increment() }
                            }
                        } else {
                            return support
                        }
                    },
                    download: { _, _, _ in URL(fileURLWithPath: "/tmp/unimplemented") }
                )
            }
            dependencies.workflowStorage = .testNoop
        }

        await store.send(.refreshModelSupport) {
            $0.isLoadingSupport = true
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isLoadingSupport = true
            $0.errorMessage = nil
        }

        await store.send(.refreshModelSupport) {
            $0.isLoadingSupport = true
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isLoadingSupport = false
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isLoadingSupport = true
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.sttModelSupportLoaded(instanceId: instanceId, support: support))) {
            $0.modelSupport = support
            $0.isLoadingSupport = false
            $0.errorMessage = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isLoadingSupport = false
        }

        await store.finish()

        let cancellations = await cancellationRecorder.value()
        XCTAssertEqual(cancellations, 1)
    }
}
