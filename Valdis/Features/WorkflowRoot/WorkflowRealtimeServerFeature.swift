//
//  WorkflowRealtimeServerFeature.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WorkflowRealtimeServerFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: WorkflowErrorEvent] = [:]
        var statusByInstance: [UUID: RealtimeServerWorkflowStatus] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case reconfigureRequested(RealtimeServerReconfigureIntent)
        case startRequested(RealtimeServerStartIntent)
        case stopRequested(RealtimeServerStopIntent)
        case workflowEvent(RealtimeServerWorkflowEvent)
        case workflowFinished(UUID)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case event(WorkflowRealtimeServerDelegateEvent)
    }

    @Dependency(\.realtimeServerWorkflow)
    private var realtimeServerWorkflow

    enum CancelID: Hashable {
        case request(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .reconfigureRequested(intent):
                state.progressByInstance[intent.instanceId] = true
                state.errorsByInstance[intent.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: intent.instanceId, isActive: true)))),
                    run(intent: .reconfigure(intent), instanceId: intent.instanceId)
                )

            case let .startRequested(intent):
                state.progressByInstance[intent.instanceId] = true
                state.errorsByInstance[intent.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: intent.instanceId, isActive: true)))),
                    run(intent: .startLocal(intent), instanceId: intent.instanceId)
                )

            case let .stopRequested(intent):
                state.progressByInstance[intent.instanceId] = true
                state.errorsByInstance[intent.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: intent.instanceId, isActive: true)))),
                    run(intent: .stopLocal(intent), instanceId: intent.instanceId)
                )

            case let .workflowEvent(event):
                switch event {
                case let .status(instanceId, status):
                    state.statusByInstance[instanceId] = status

                    let payload = WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: status)

                    switch status {
                    case let .failed(failure):
                        let error = WorkflowErrorEvent(
                            instanceId: instanceId,
                            message: failure.message
                        )
                        state.errorsByInstance[instanceId] = error
                        return .merge(
                            .send(.delegate(.event(.statusChanged(payload)))),
                            .send(.delegate(.error(error)))
                        )

                    default:
                        state.errorsByInstance[instanceId] = nil
                        return .send(.delegate(.event(.statusChanged(payload))))
                    }
                }

            case let .workflowFinished(instanceId):
                state.progressByInstance[instanceId] = false
                return .send(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

            case let .delegate(.progress(event)):
                state.progressByInstance[event.instanceId] = event.isActive
                if event.isActive {
                    state.errorsByInstance[event.instanceId] = nil
                }
                return .none

            case let .delegate(.error(event)):
                state.progressByInstance[event.instanceId] = false
                state.errorsByInstance[event.instanceId] = event
                return .none

            case let .delegate(.event(event)):
                switch event {
                case let .statusChanged(payload):
                    state.statusByInstance[payload.instanceId] = payload.status
                }
                return .none
            }
        }
    }

    private func run(intent: ServerAppIntent, instanceId: UUID) -> Effect<Action> {
        .run { [realtimeServerWorkflow] send in
            let stream = await realtimeServerWorkflow.run(intent)
            for await event in stream {
                await send(.workflowEvent(event))
            }
            await send(.workflowFinished(instanceId))
        }
        .cancellable(id: CancelID.request(instanceId), cancelInFlight: true)
    }
}
