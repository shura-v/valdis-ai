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
        case transportEvent(capability: Capability, provider: ProviderSnapshot, event: CapabilityTransportEvent)
        case transportStreamFinished(capability: Capability, provider: ProviderSnapshot)
    }

    @Dependency(\.selectionObservation) private var selectionObservation
    @Dependency(\.capabilityPipelineMirror) private var pipelineMirror
    @Dependency(\.capabilityPipelineState) private var pipelineState
    @Dependency(\.capabilityTransport) private var capabilityTransport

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

                let updateEffect = Effect<Action>.merge(
                    mirrorEffect(for: pipelineState),
                    broadcastEffect(for: pipelineState)
                )
                let stopEffect = stopTransportEffect(capability: capability)
                if let provider {
                    let startEffect = startTransportEffect(capability: capability, provider: provider)
                    return .concatenate(updateEffect, stopEffect, startEffect)
                } else {
                    return .concatenate(updateEffect, stopEffect)
                }

            case let .transportEvent(capability, provider, event):
                guard providerMatches(capability: capability, provider: provider, pipelines: state.pipelines) else {
                    return .none
                }
                handleTransportEvent(&state.pipelines, capability: capability, event: event)
                guard let pipelineState = state.pipelines[capability] else { return .none }
                return .merge(
                    mirrorEffect(for: pipelineState),
                    broadcastEffect(for: pipelineState)
                )

            case let .transportStreamFinished(capability, provider):
                guard providerMatches(capability: capability, provider: provider, pipelines: state.pipelines) else {
                    return .none
                }
                guard var pipeline = state.pipelines[capability] else { return .none }
                if pipeline.selection.provider == nil {
                    pipeline.transport.phase = .blocked
                    pipeline.transport.connectionId = nil
                } else if pipeline.selection.provider?.requiresConnection == true {
                    pipeline.transport.phase = .idle
                    pipeline.transport.connectionId = nil
                } else {
                    pipeline.transport.phase = .localReady
                    pipeline.transport.connectionId = nil
                }
                pipeline.session = updatedSessionState(from: pipeline.session, transport: pipeline.transport)
                state.pipelines[capability] = pipeline
                return .merge(
                    mirrorEffect(for: pipeline),
                    broadcastEffect(for: pipeline)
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
        let session = updatedSessionState(from: pipeline.session, transport: transport)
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
        from state: CapabilityTransportState,
        provider: ProviderSnapshot?
    ) -> CapabilityTransportState {
        guard let provider else {
            var next = state
            next.phase = .blocked
            next.providerId = nil
            next.connectionId = nil
            next.failure = nil
            return next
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
        from state: CapabilitySessionState,
        transport: CapabilityTransportState
    ) -> CapabilitySessionState {
        var next = state
        switch transport.phase {
        case .ready, .localReady:
            next.phase = .active
        case .connecting:
            next.phase = .establishing
        default:
            next.phase = .idle
        }
        return next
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

    private func startTransportEffect(
        capability: Capability,
        provider: ProviderSnapshot
    ) -> Effect<Action> {
        let providerSnapshot = provider
        return .run { [capabilityTransport] send in
            do {
                let stream = try await capabilityTransport.start(capability, provider)
                for await event in stream {
                    guard Task.isCancelled == false else { return }
                    await send(.transportEvent(capability: capability, provider: providerSnapshot, event: event))
                }
                guard Task.isCancelled == false else { return }
                await send(.transportStreamFinished(capability: capability, provider: providerSnapshot))
            } catch {
                guard Task.isCancelled == false else { return }
                let failure = CapabilityTransportFailure(
                    reason: .unknown,
                    underlyingError: String(describing: error)
                )
                await send(
                    .transportEvent(
                        capability: capability,
                        provider: providerSnapshot,
                        event: .failed(connectionId: nil, failure: failure)
                    )
                )
            }
        }
        .cancellable(id: CancelID.transportObservation(capability), cancelInFlight: true)
    }

    private func stopTransportEffect(capability: Capability) -> Effect<Action> {
        .concatenate(
            .run { [capabilityTransport] _ in
                await capabilityTransport.stop(capability)
            },
            .cancel(id: CancelID.transportObservation(capability))
        )
    }

    private func handleTransportEvent(
        _ pipelines: inout [Capability: PipelineState],
        capability: Capability,
        event: CapabilityTransportEvent
    ) {
        guard var pipeline = pipelines[capability] else { return }
        switch event {
        case let .connecting(connectionId):
            pipeline.transport.phase = .connecting
            pipeline.transport.connectionId = connectionId
            pipeline.transport.failure = nil
        case let .ready(connectionId):
            pipeline.transport.phase = .ready
            pipeline.transport.connectionId = connectionId
            pipeline.transport.failure = nil
        case let .failed(connectionId, failure):
            pipeline.transport.phase = .failed
            pipeline.transport.connectionId = connectionId
            pipeline.transport.failure = failure
        case let .stopped(connectionId):
            pipeline.transport.phase = .stopping
            pipeline.transport.connectionId = connectionId
        }
        pipeline.session = updatedSessionState(from: pipeline.session, transport: pipeline.transport)
        pipelines[capability] = pipeline
    }

    private func providerMatches(
        capability: Capability,
        provider: ProviderSnapshot,
        pipelines: [Capability: PipelineState]
    ) -> Bool {
        guard let pipeline = pipelines[capability] else { return false }
        return pipeline.selection.provider == provider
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
            return "Failed to establish connection."
        case .disconnected:
            return "Connection was lost."
        case .unknown:
            return underlyingError ?? "Unknown error."
        }
    }
}

private enum CancelID: Hashable {
    case selectionObservation(Capability)
    case transportObservation(Capability)
}

private extension CapabilityPipelineFeature {
    static func initialPipelines() -> [Capability: PipelineState] {
        Capability.allCases.reduce(into: [:]) { result, capability in
            result[capability] = PipelineState(capability: capability)
        }
    }
}
