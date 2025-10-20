//
//  WorkflowSettingsFeature.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WorkflowSettingsFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: WorkflowErrorEvent] = [:]
        var snapshotsByInstance: [UUID: WorkflowSettingsSnapshot] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case setFirstLaunchRequested(WorkflowSettingsSetFirstLaunchIntent)
        case setFirstLaunchResponse(UUID, Result<WorkflowSettingsSnapshot, WorkflowErrorEvent>)
        case setInitialSetupCompleteRequested(WorkflowSettingsSetInitialSetupCompleteIntent)
        case setInitialSetupCompleteResponse(UUID, Result<WorkflowSettingsSnapshot, WorkflowErrorEvent>)
        case delegate(DelegateAction)
    }

    @CasePathable
    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case snapshotUpdated(WorkflowSettingsSnapshotPayload)
        case failed(WorkflowErrorEvent)
    }

    @Dependency(\.workflowSettings)
    private var workflowSettings

    enum CancelID: Hashable {
        case request(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .setFirstLaunchRequested(intent):
                state.progressByInstance[intent.instanceId] = true
                state.errorsByInstance[intent.instanceId] = nil
                let progressEvent = WorkflowProgressEvent(instanceId: intent.instanceId, isActive: true)

                return .merge(
                    .send(.delegate(.progress(progressEvent))),
                    .run { [workflowSettings] send in
                        do {
                            let snapshot = try await workflowSettings.setFirstLaunch(intent)
                            await send(.setFirstLaunchResponse(intent.instanceId, .success(snapshot)))
                        } catch {
                            await send(
                                .setFirstLaunchResponse(
                                    intent.instanceId,
                                    .failure(Self.errorEvent(error, instanceId: intent.instanceId))
                                )
                            )
                        }
                    }
                    .cancellable(id: CancelID.request(intent.instanceId), cancelInFlight: true)
                )

            case let .setFirstLaunchResponse(instanceId, result):
                state.progressByInstance[instanceId] = false
                let progressEvent = WorkflowProgressEvent(instanceId: instanceId, isActive: false)

                switch result {
                case let .success(snapshot):
                    state.snapshotsByInstance[instanceId] = snapshot
                    state.errorsByInstance[instanceId] = nil
                    let payload = WorkflowSettingsSnapshotPayload(instanceId: instanceId, snapshot: snapshot)

                    return .merge(
                        .send(.delegate(.progress(progressEvent))),
                        .send(.delegate(.snapshotUpdated(payload)))
                    )

                case let .failure(error):
                    state.errorsByInstance[instanceId] = error

                    return .merge(
                        .send(.delegate(.progress(progressEvent))),
                        .send(.delegate(.failed(error)))
                    )
                }

            case let .setInitialSetupCompleteRequested(intent):
                state.progressByInstance[intent.instanceId] = true
                state.errorsByInstance[intent.instanceId] = nil
                let progressEvent = WorkflowProgressEvent(instanceId: intent.instanceId, isActive: true)

                return .merge(
                    .send(.delegate(.progress(progressEvent))),
                    .run { [workflowSettings] send in
                        do {
                            let snapshot = try await workflowSettings.setInitialSetupComplete(intent)
                            await send(.setInitialSetupCompleteResponse(intent.instanceId, .success(snapshot)))
                        } catch {
                            await send(
                                .setInitialSetupCompleteResponse(
                                    intent.instanceId,
                                    .failure(Self.errorEvent(error, instanceId: intent.instanceId))
                                )
                            )
                        }
                    }
                    .cancellable(id: CancelID.request(intent.instanceId), cancelInFlight: true)
                )

            case let .setInitialSetupCompleteResponse(instanceId, result):
                state.progressByInstance[instanceId] = false
                let progressEvent = WorkflowProgressEvent(instanceId: instanceId, isActive: false)

                switch result {
                case let .success(snapshot):
                    state.snapshotsByInstance[instanceId] = snapshot
                    state.errorsByInstance[instanceId] = nil
                    let payload = WorkflowSettingsSnapshotPayload(instanceId: instanceId, snapshot: snapshot)

                    return .merge(
                        .send(.delegate(.progress(progressEvent))),
                        .send(.delegate(.snapshotUpdated(payload)))
                    )

                case let .failure(error):
                    state.errorsByInstance[instanceId] = error

                    return .merge(
                        .send(.delegate(.progress(progressEvent))),
                        .send(.delegate(.failed(error)))
                    )
                }

            case let .delegate(.progress(event)):
                state.progressByInstance[event.instanceId] = event.isActive
                if event.isActive {
                    state.errorsByInstance[event.instanceId] = nil
                }
                return .none

            case let .delegate(.snapshotUpdated(payload)):
                state.snapshotsByInstance[payload.instanceId] = payload.snapshot
                return .none

            case let .delegate(.failed(error)):
                state.progressByInstance[error.instanceId] = false
                state.errorsByInstance[error.instanceId] = error
                return .none
            }
        }
    }
}

typealias WorkflowSettingsDelegateEvent = WorkflowSettingsFeature.DelegateAction

struct WorkflowSettingsSetFirstLaunchIntent: Equatable, Sendable {
    var instanceId: UUID
    var isFirstLaunch: Bool
}

struct WorkflowSettingsSetInitialSetupCompleteIntent: Equatable, Sendable {
    var instanceId: UUID
    var isInitialSetupComplete: Bool
}

struct WorkflowSettingsSnapshot: Equatable, Sendable {
    var isFirstLaunch: Bool
    var isInitialSetupComplete: Bool
    var isLocalRealtimeServerEnabled: Bool
    var realtimeLocalServerPort: Int
}

struct WorkflowSettingsSnapshotPayload: Equatable, Sendable {
    var instanceId: UUID
    var snapshot: WorkflowSettingsSnapshot
}

extension WorkflowSettingsFeature {
    private static func errorEvent(_ error: Error, instanceId: UUID) -> WorkflowErrorEvent {
        WorkflowErrorEvent(
            instanceId: instanceId,
            message: String(describing: error)
        )
    }
}
