import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class TTSSelectionFeatureTests: XCTestCase {
    func testRefreshVoicesCancelsInFlightRequest() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: instanceId, kind: .apple)
        let callCounter = CallCounter()
        let cancellationRecorder = CancellationRecorder()

        var initialState = TTSSelectionFeature.State()
        initialState.instanceId = instanceId
        initialState.provider = provider
        initialState.languages = ["en"]
        initialState.selectedLanguage = "en"
        initialState.selectedVoiceID = "voice-existing"
        initialState.isSelectionValid = true

        let voice = TTSVoice(id: "voice-existing", name: "Existing", language: "en-US")

        let store = TestStore(initialState: initialState) {
            TTSSelectionFeature()
        } withDependencies: { dependencies in
            dependencies.workflowSessions.resolveTTS = { _ in
                let call = await callCounter.next()
                return WorkflowTTSSession(
                    listVoices: {
                        if call == 1 {
                            return try await withTaskCancellationHandler {
                                try await Task.sleep(nanoseconds: 1_000_000_000)
                                XCTFail("First listVoices call should be cancelled")
                                return []
                            } onCancel: {
                                Task { await cancellationRecorder.increment() }
                            }
                        } else {
                            return [voice]
                        }
                    }
                )
            }
            dependencies.appleTTSVoices.invalidateVoiceCache = {}
            dependencies.workflowStorage = .testNoop
        }

        await store.send(.refreshVoices(forceRefresh: false)) {
            $0.isBusy = true
            $0.error = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isBusy = true
            $0.error = nil
        }

        await store.send(.refreshVoices(forceRefresh: false)) {
            $0.isBusy = true
            $0.error = nil
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isBusy = false
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: true))) {
            $0.isBusy = true
            $0.error = nil
        }

        await store.receive(.runtimeEvent(.ttsLanguagesListed(instanceId: instanceId, languages: ["en"]))) {
            $0.languages = ["en"]
        }

        await store.receive(.runtimeEvent(.ttsVoicesListed(instanceId: instanceId, voices: [voice]))) {
            $0.voices = [voice]
            $0.isSelectionValid = true
        }

        await store.receive(.validateSelection) {
            $0.isSelectionValid = true
        }

        await store.receive(.runtimeEvent(.progress(instanceId: instanceId, isActive: false))) {
            $0.isBusy = false
        }

        await store.finish()

        let cancellations = await cancellationRecorder.value()
        XCTAssertEqual(cancellations, 1)
    }
}
