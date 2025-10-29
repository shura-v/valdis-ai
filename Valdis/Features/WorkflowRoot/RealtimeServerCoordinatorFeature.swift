//
//  RealtimeServerCoordinatorFeature.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct RealtimeServerCoordinatorFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: CoordinatorErrorEvent] = [:]
        var statusByInstance: [UUID: RealtimeServerStatus] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case reconfigureRequested(RealtimeServerReconfigureRequest)
        case startRequested(RealtimeServerStartRequest)
        case stopRequested(RealtimeServerStopRequest)
        case serverEvent(UUID, RealtimeServerEvent)
        case operationFinished(UUID)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(CoordinatorProgressEvent)
        case error(CoordinatorErrorEvent)
        case event(RealtimeServerDelegateEvent)
    }

    @Dependency(\.realtimeServerClient)
    private var realtimeServerClient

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

            case let .serverEvent(instanceId, event):
                let status = RealtimeServerStatus(event: event)
                state.statusByInstance[instanceId] = status

                let payload = RealtimeServerStatusPayload(instanceId: instanceId, status: status)

                switch event {
                case let .failed(error):
                    let failure = CoordinatorErrorEvent(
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

            case let .operationFinished(instanceId):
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

    private func runConfigure(_ request: RealtimeServerReconfigureRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { client in
                await client.configure(request.configuration)
            }
        )
    }

    private func runStart(_ request: RealtimeServerStartRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { client in
                await client.start(request.port)
            }
        )
    }

    private func runStop(_ request: RealtimeServerStopRequest) -> Effect<Action> {
        run(
            instanceId: request.instanceId,
            operation: { client in
                await client.stop()
            }
        )
    }

    private func run(
        instanceId: UUID,
        operation: @escaping @Sendable (RealtimeServerClient) async -> RealtimeServerEvent
    ) -> Effect<Action> {
        .run { [realtimeServerClient] send in
            let event = await operation(realtimeServerClient)
            await send(.serverEvent(instanceId, event))
            await send(.operationFinished(instanceId))
        }
        .cancellable(id: CancelID.server(instanceId), cancelInFlight: true)
    }
}

struct RealtimeServerReconfigureRequest: Equatable, Sendable {
    let instanceId: UUID
    let configuration: RealtimeServerConfiguration
}

struct RealtimeServerStartRequest: Equatable, Sendable {
    let instanceId: UUID
    let port: Int
}

struct RealtimeServerStopRequest: Equatable, Sendable {
    let instanceId: UUID
}

struct CoordinatorProgressEvent: Equatable, Sendable {
    var instanceId: UUID
    var isActive: Bool
}

struct CoordinatorErrorEvent: Equatable, Sendable {
    var instanceId: UUID
    var message: String
}

extension CoordinatorErrorEvent: Error {}

enum RealtimeServerStatus: Equatable, Sendable {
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

enum RealtimeServerDelegateEvent: Equatable, Sendable {
    case statusChanged(RealtimeServerStatusPayload)
}

struct RealtimeServerStatusPayload: Equatable, Sendable {
    var instanceId: UUID
    var status: RealtimeServerStatus
}
