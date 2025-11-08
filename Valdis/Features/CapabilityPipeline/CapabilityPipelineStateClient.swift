//
//  CapabilityPipelineStateClient.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-11-08.
//

import Dependencies
import Foundation
import XCTestDynamicOverlay

struct CapabilityPipelineStateClient: Sendable {
    var publish: @Sendable (_ state: CapabilityPipelineFeature.PipelineState) async -> Void
    var observe: @Sendable (_ capability: Capability) async -> AsyncStream<CapabilityPipelineFeature.PipelineState>
    var current: @Sendable (_ capability: Capability) async -> CapabilityPipelineFeature.PipelineState?
}

extension CapabilityPipelineStateClient {
    static let unimplemented = Self(
        publish: { _ in
            XCTFail("CapabilityPipelineStateClient.publish is unimplemented")
        },
        observe: { capability in
            XCTFail("CapabilityPipelineStateClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in continuation.finish() }
        },
        current: { capability in
            XCTFail("CapabilityPipelineStateClient.current(\(capability)) is unimplemented")
            return nil
        }
    )

    static func live() -> Self {
        let observer = CapabilityPipelineStateObserver()
        return Self(
            publish: { await observer.publish($0) },
            observe: { await observer.observe(capability: $0) },
            current: { await observer.current(capability: $0) }
        )
    }
}

private actor CapabilityPipelineStateObserver {
    private var states: [Capability: CapabilityPipelineFeature.PipelineState] = [:]
    private var continuations: [Capability: [UUID: AsyncStream<CapabilityPipelineFeature.PipelineState>.Continuation]] = [:]

    func publish(_ state: CapabilityPipelineFeature.PipelineState) {
        states[state.capability] = state
        guard let capabilityContinuations = continuations[state.capability] else { return }
        for continuation in capabilityContinuations.values {
            continuation.yield(state)
        }
    }

    func observe(capability: Capability) -> AsyncStream<CapabilityPipelineFeature.PipelineState> {
        AsyncStream { continuation in
            let id = UUID()
            if let state = states[capability] {
                continuation.yield(state)
            }

            if continuations[capability] != nil {
                continuations[capability]?[id] = continuation
            } else {
                continuations[capability] = [id: continuation]
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.removeContinuation(capability: capability, id: id) }
            }
        }
    }

    private func removeContinuation(capability: Capability, id: UUID) {
        continuations[capability]?[id] = nil
        if continuations[capability]?.isEmpty == true {
            continuations[capability] = nil
        }
    }

    func current(capability: Capability) -> CapabilityPipelineFeature.PipelineState? {
        states[capability]
    }
}

private enum CapabilityPipelineStateClientKey: DependencyKey, TestDependencyKey {
    static let liveValue: CapabilityPipelineStateClient = .unimplemented
    static let testValue: CapabilityPipelineStateClient = .unimplemented
    static let previewValue: CapabilityPipelineStateClient = .unimplemented
}

extension DependencyValues {
    var capabilityPipelineState: CapabilityPipelineStateClient {
        get { self[CapabilityPipelineStateClientKey.self] }
        set { self[CapabilityPipelineStateClientKey.self] = newValue }
    }
}
