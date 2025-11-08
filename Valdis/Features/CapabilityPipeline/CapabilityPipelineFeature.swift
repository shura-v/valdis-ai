//
//  CapabilityPipelineFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-11-08.
//

import ComposableArchitecture
import Foundation

@Reducer
struct CapabilityPipelineFeature {
    @ObservableState
    struct State: Equatable {
        var pipelines: [Capability: PipelineState]
        var hasStartedSelectionObservation = false

        init(
            pipelines: [Capability: PipelineState] = CapabilityPipelineFeature.initialPipelines()
        ) {
            self.pipelines = pipelines
        }
    }

    enum Action: Equatable {
        case task
        case selectionObserved(capability: Capability, provider: ProviderSnapshot?)
    }

    @Dependency(\.selectionObservation) private var selectionObservation
    @Dependency(\.capabilityPipelineMirror) private var pipelineMirror
    @Dependency(\.capabilityPipelineState) private var pipelineState

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.hasStartedSelectionObservation == false else { return .none }
                state.hasStartedSelectionObservation = true
                return observeSelections()

            case let .selectionObserved(capability, provider):
                updatePipeline(&state.pipelines, capability: capability, provider: provider)
                guard let pipelineState = state.pipelines[capability] else { return .none }
                return .merge(
                    mirrorEffect(for: pipelineState),
                    broadcastEffect(for: pipelineState)
                )

            }
        }
    }

    private func observeSelections() -> Effect<Action> {
        .merge(
            Capability.allCases.map { capability in
                observe(capability: capability)
            }
        )
    }

    private func observe(capability: Capability) -> Effect<Action> {
        .run { [selectionObservation] send in
            let stream = await selectionObservation.observe(capability)
            for await provider in stream {
                await send(.selectionObserved(capability: capability, provider: provider))
            }
        }
        .cancellable(id: CancelID.selectionObservation(capability), cancelInFlight: true)
    }

    private func updatePipeline(
        _ pipelines: inout [Capability: PipelineState],
        capability: Capability,
        provider: ProviderSnapshot?
    ) {
        let pipeline = pipelines[capability] ?? PipelineState(capability: capability)
        let selection = updatedSelectionState(from: pipeline.selection, provider: provider)
        let transport = updatedTransportState(from: pipeline.transport, provider: provider)
        let session = updatedSessionState(from: pipeline.session, provider: provider)
        pipelines[capability] = PipelineState(
            capability: pipeline.capability,
            selection: selection,
            transport: transport,
            session: session
        )
    }

    private func updatedSelectionState(
        from state: CapabilitySelectionState,
        provider: ProviderSnapshot?
    ) -> CapabilitySelectionState {
        var next = state
        next.provider = provider
        next.isValid = provider != nil
        return next
    }

    private func updatedTransportState(
        from _: CapabilityTransportState,
        provider: ProviderSnapshot?
    ) -> CapabilityTransportState {
        guard let provider else {
            return CapabilityTransportState(phase: .blocked, providerId: nil, connectionId: nil, failure: nil)
        }

        if provider.requiresConnection {
            return CapabilityTransportState(
                phase: .idle,
                providerId: provider.id,
                connectionId: nil,
                failure: nil
            )
        } else {
            return CapabilityTransportState(
                phase: .localReady,
                providerId: provider.id,
                connectionId: nil,
                failure: nil
            )
        }
    }

    private func updatedSessionState(
        from _: CapabilitySessionState,
        provider _: ProviderSnapshot?
    ) -> CapabilitySessionState {
        CapabilitySessionState(phase: .idle)
    }

    private func mirrorEffect(for pipeline: PipelineState) -> Effect<Action> {
        .run { [pipelineMirror] _ in
            await pipelineMirror.update(pipeline)
        }
    }

    private func broadcastEffect(for pipeline: PipelineState) -> Effect<Action> {
        .run { [pipelineState] _ in
            await pipelineState.publish(pipeline)
        }
    }
}

extension CapabilityPipelineFeature {
    struct PipelineState: Equatable {
        var capability: Capability
        var selection: CapabilitySelectionState
        var transport: CapabilityTransportState
        var session: CapabilitySessionState

        init(
            capability: Capability,
            selection: CapabilitySelectionState = .init(),
            transport: CapabilityTransportState = .init(),
            session: CapabilitySessionState = .init()
        ) {
            self.capability = capability
            self.selection = selection
            self.transport = transport
            self.session = session
        }
    }
}

struct CapabilitySelectionState: Equatable {
    var provider: ProviderSnapshot?
    var isValid = false
}

struct CapabilityTransportState: Equatable {
    enum Phase: Equatable {
        case idle
        case stopping
        case connecting
        case ready
        case failed
        case blocked
        case localReady
    }

    var phase: Phase
    var providerId: UUID?
    var connectionId: UUID?
    var failure: CapabilityTransportFailure?

    init(
        phase: Phase = .idle,
        providerId: UUID? = nil,
        connectionId: UUID? = nil,
        failure: CapabilityTransportFailure? = nil
    ) {
        self.phase = phase
        self.providerId = providerId
        self.connectionId = connectionId
        self.failure = failure
    }
}

struct CapabilitySessionState: Equatable {
    enum Phase: Equatable {
        case idle
        case establishing
        case active
    }

    var phase: Phase

    init(phase: Phase = .idle) {
        self.phase = phase
    }
}

extension CapabilityPipelineFeature.PipelineState {
    var isReady: Bool {
        guard selection.isValid else { return false }
        switch transport.phase {
        case .ready, .localReady:
            return true
        default:
            return false
        }
    }
}

struct CapabilityTransportFailure: Equatable {
    enum Reason: Equatable {
        case configuration
        case handshake
        case disconnected
        case unknown
    }

    var reason: Reason
    var underlyingError: String?
    var occurredAt: Date = .now

    var displayMessage: String {
        switch reason {
        case .configuration:
            return "Provider configuration is incomplete."
        case .handshake:
            return "Failed to establish a connection."
        case .disconnected:
            return "Connection to the provider was lost."
        case .unknown:
            return underlyingError ?? "Unknown transport error."
        }
    }
}

private enum CancelID: Hashable {
    case selectionObservation(Capability)
}

private extension CapabilityPipelineFeature {
    static func initialPipelines() -> [Capability: PipelineState] {
        Capability.allCases.reduce(into: [:]) { result, capability in
            result[capability] = PipelineState(capability: capability)
        }
    }
}
