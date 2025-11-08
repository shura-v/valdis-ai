import Dependencies
import Foundation

struct CapabilityPipelineMirrorClient {
    var update: @Sendable (_ state: CapabilityPipelineFeature.PipelineState) async -> Void
}

extension CapabilityPipelineMirrorClient {
    static let noop = Self(update: { _ in })

    static func live(
        stateRegistry: CapabilitySessionStateRegistry
    ) -> Self {
        Self { pipelineState in
            await stateRegistry.updateState(for: pipelineState.capability) { sessionState in
                sessionState.provider = pipelineState.selection.provider
                sessionState.connectionId = pipelineState.transport.connectionId
                sessionState.failure = pipelineState.transport.failure.map { failure in
                    SessionFailure(
                        reason: nil,
                        message: failure.displayMessage,
                        occurredAt: failure.occurredAt
                    )
                }
                sessionState.phase = mapPhase(from: pipelineState)
            }
        }
    }
}

private func mapPhase(
    from state: CapabilityPipelineFeature.PipelineState
) -> SessionPhase {
    guard state.selection.provider != nil else { return .idle }
    switch state.transport.phase {
    case .idle:
        return .idle
    case .stopping:
        return .disconnecting
    case .connecting:
        return .connecting
    case .ready, .localReady:
        return .connected
    case .failed:
        return .failed
    case .blocked:
        return .idle
    }
}

private enum CapabilityPipelineMirrorClientKey: DependencyKey {
    static let liveValue: CapabilityPipelineMirrorClient = .noop
    static let testValue: CapabilityPipelineMirrorClient = .noop
    static let previewValue: CapabilityPipelineMirrorClient = .noop
}

extension DependencyValues {
    var capabilityPipelineMirror: CapabilityPipelineMirrorClient {
        get { self[CapabilityPipelineMirrorClientKey.self] }
        set { self[CapabilityPipelineMirrorClientKey.self] = newValue }
    }
}
