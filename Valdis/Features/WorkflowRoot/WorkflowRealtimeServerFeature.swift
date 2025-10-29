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
        var statusByInstance: [UUID: WorkflowRealtimeServerStatus] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case reconfigureRequested(WorkflowRealtimeServerReconfigureRequest)
        case startRequested(WorkflowRealtimeServerStartRequest)
        case stopRequested(WorkflowRealtimeServerStopRequest)
        case workflowEvent(UUID, RealtimeServerEvent)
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
        case server(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .reconfigureRequested(request):
                state.progressByInstance[request.instanceId] = true
                state.errorsByInstance[request.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: request.instanceId, isActive: true)))),
                    runConfigure(request)
                )

            case let .startRequested(request):
                state.progressByInstance[request.instanceId] = true
                state.errorsByInstance[request.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: request.instanceId, isActive: true)))),
                    runStart(request)
                )

            case let .stopRequested(request):
                state.progressByInstance[request.instanceId] = true
                state.errorsByInstance[request.instanceId] = nil

                return .merge(
                    .send(.delegate(.progress(.init(instanceId: request.instanceId, isActive: true)))),
                    runStop(request)
                )

            case let .workflowEvent(instanceId, event):
                let status = WorkflowRealtimeServerStatus(event: event)
                state.statusByInstance[instanceId] = status

                let payload = WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: status)

                switch event {
                case let .failed(error):
                    let failure = WorkflowErrorEvent(
                        instanceId: instanceId,
                        message: error.message
                    )
                    state.errorsByInstance[instanceId] = failure
                    return .merge(
                        .send(.delegate(.event(.statusChanged(payload)))),
                        .send(.delegate(.error(failure)))
                    )
                default:
                    state.errorsByInstance[instanceId] = nil
                    return .send(.delegate(.event(.statusChanged(payload))))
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

    private func runConfigure(_ request: WorkflowRealtimeServerReconfigureRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { workflow in
                await workflow.configure(request.configuration)
            }
        )
    }

    private func runStart(_ request: WorkflowRealtimeServerStartRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { workflow in
                await workflow.start(request.port)
            }
        )
    }

    private func runStop(_ request: WorkflowRealtimeServerStopRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { workflow in
                await workflow.stop()
            }
        )
    }

    private func run(
        instanceId: UUID,
        operation: @escaping @Sendable (RealtimeServerWorkflowClient) async -> RealtimeServerEvent
    ) -> Effect<Action> {
        .run { [realtimeServerWorkflow] send in
            let event = await operation(realtimeServerWorkflow)
            await send(.workflowEvent(instanceId, event))
            await send(.workflowFinished(instanceId))
        }
        .cancellable(id: CancelID.server(instanceId), cancelInFlight: true)
    }
}

struct WorkflowRealtimeServerReconfigureRequest: Equatable, Sendable {
    let instanceId: UUID
    let configuration: RealtimeServerConfiguration
}

struct WorkflowRealtimeServerStartRequest: Equatable, Sendable {
    let instanceId: UUID
    let port: Int
}

struct WorkflowRealtimeServerStopRequest: Equatable, Sendable {
    let instanceId: UUID
}

struct WorkflowProgressEvent: Equatable, Sendable {
    var instanceId: UUID
    var isActive: Bool
}

struct WorkflowErrorEvent: Equatable, Sendable {
    var instanceId: UUID
    var message: String
}

extension WorkflowErrorEvent: Error {}

enum WorkflowRealtimeServerStatus: Equatable, Sendable {
    case configured(RealtimeServerConfiguration)
    case started(RealtimeServerEndpoint)
    case stopped
    case failed(RealtimeServerError)

    init(event: RealtimeServerEvent) {
        switch event {
        case let .configured(configuration):
            self = .configured(configuration)
        case let .started(endpoint):
            self = .started(endpoint)
        case .stopped:
            self = .stopped
        case let .failed(error):
            self = .failed(error)
        }
    }
}

enum WorkflowRealtimeServerDelegateEvent: Equatable, Sendable {
    case statusChanged(WorkflowRealtimeServerStatusPayload)
}

struct WorkflowRealtimeServerStatusPayload: Equatable, Sendable {
    var instanceId: UUID
    var status: WorkflowRealtimeServerStatus
}
