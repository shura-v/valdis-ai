import ComposableArchitecture
@testable import Valdis
import XCTest

actor SelectionContinuationStore {
    private var continuations: [Capability: AsyncStream<ProviderSnapshot?>.Continuation] = [:]

    func set(_ continuation: AsyncStream<ProviderSnapshot?>.Continuation, for capability: Capability) {
        continuations[capability] = continuation
    }

    func send(_ provider: ProviderSnapshot?, to capability: Capability) {
        continuations[capability]?.yield(provider)
    }

    func finishAll() {
        continuations.values.forEach { $0.finish() }
        continuations.removeAll()
    }
}

actor PipelineMirrorRecorder {
    private var statesByCapability: [Capability: [CapabilityPipelineFeature.PipelineState]] = [:]

    func record(_ state: CapabilityPipelineFeature.PipelineState) {
        statesByCapability[state.capability, default: []].append(state)
    }

    func states(for capability: Capability) -> [CapabilityPipelineFeature.PipelineState] {
        statesByCapability[capability] ?? []
    }
}

actor PipelineStateRecorder {
    private var statesByCapability: [Capability: [CapabilityPipelineFeature.PipelineState]] = [:]

    func record(_ state: CapabilityPipelineFeature.PipelineState) {
        statesByCapability[state.capability, default: []].append(state)
    }

    func states(for capability: Capability) -> [CapabilityPipelineFeature.PipelineState] {
        statesByCapability[capability] ?? []
    }
}

@MainActor
final class CapabilityPipelineFeatureTests: XCTestCase {
    func testRemoteProviderSelectionUpdatesPipeline() async {
        let continuationStore = SelectionContinuationStore()
        let mirrorRecorder = PipelineMirrorRecorder()
        let stateRecorder = PipelineStateRecorder()

        let store = TestStore(initialState: CapabilityPipelineFeature.State()) {
            CapabilityPipelineFeature()
        } withDependencies: {
            $0.selectionObservation.observe = { capability in
                AsyncStream { continuation in
                    Task { await continuationStore.set(continuation, for: capability) }
                }
            }
            $0.capabilityPipelineMirror.update = { state in
                await mirrorRecorder.record(state)
            }
            $0.capabilityPipelineState.publish = { state in
                await stateRecorder.record(state)
            }
            $0.capabilityPipelineState.observe = { _ in AsyncStream { $0.finish() } }
            $0.capabilityPipelineState.current = { _ in nil }
        }

        await store.send(.task) {
            $0.hasStartedSelectionObservation = true
        }

        let remoteProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com",
            authKind: .none
        )

        await continuationStore.send(remoteProvider, to: .llm)

        await store.receive(.selectionObserved(capability: .llm, provider: remoteProvider)) {
            guard var pipeline = $0.pipelines[.llm] else { return }
            pipeline.selection.provider = remoteProvider
            pipeline.selection.isValid = true
            pipeline.transport.phase = .idle
            pipeline.transport.providerId = remoteProvider.id
            pipeline.transport.failure = nil
            pipeline.session = CapabilitySessionState(phase: .idle)
            $0.pipelines[.llm] = pipeline
        }

        let pipeline = store.state.pipelines[.llm]!
        XCTAssertFalse(pipeline.isReady) // remote provider still needs transport handshake
        let recorded = await mirrorRecorder.states(for: .llm)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.transport.phase, .idle)
        let mirroredStates = await stateRecorder.states(for: .llm)
        XCTAssertEqual(mirroredStates.count, 1)

        await continuationStore.finishAll()
        await store.finish()
    }

    func testLocalProviderBecomesReadyImmediately() async {
        let continuationStore = SelectionContinuationStore()
        let mirrorRecorder = PipelineMirrorRecorder()
        let stateRecorder = PipelineStateRecorder()

        let store = TestStore(initialState: CapabilityPipelineFeature.State()) {
            CapabilityPipelineFeature()
        } withDependencies: {
            $0.selectionObservation.observe = { capability in
                AsyncStream { continuation in
                    Task { await continuationStore.set(continuation, for: capability) }
                }
            }
            $0.capabilityPipelineMirror.update = { state in
                await mirrorRecorder.record(state)
            }
            $0.capabilityPipelineState.publish = { state in
                await stateRecorder.record(state)
            }
            $0.capabilityPipelineState.observe = { _ in AsyncStream { $0.finish() } }
            $0.capabilityPipelineState.current = { _ in nil }
        }

        await store.send(.task) {
            $0.hasStartedSelectionObservation = true
        }

        let localProvider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .apple,
            label: "Apple",
            baseURL: "",
            authKind: .none
        )

        await continuationStore.send(localProvider, to: .tts)

        await store.receive(.selectionObserved(capability: .tts, provider: localProvider)) {
            guard var pipeline = $0.pipelines[.tts] else { return }
            pipeline.selection.provider = localProvider
            pipeline.selection.isValid = true
            pipeline.transport.phase = .localReady
            pipeline.transport.providerId = localProvider.id
            pipeline.transport.failure = nil
            pipeline.session = CapabilitySessionState(phase: .idle)
            $0.pipelines[.tts] = pipeline
        }

        let pipeline = store.state.pipelines[.tts]!
        XCTAssertTrue(pipeline.isReady)
        XCTAssertNil(pipeline.transport.failure)
        let recorded = await mirrorRecorder.states(for: .tts)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.transport.phase, .localReady)
        let mirroredStates = await stateRecorder.states(for: .tts)
        XCTAssertEqual(mirroredStates.count, 1)

        await continuationStore.finishAll()
        await store.finish()
    }
}
