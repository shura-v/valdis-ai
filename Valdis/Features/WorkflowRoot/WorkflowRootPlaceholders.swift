//
//  WorkflowRootPlaceholders.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WorkflowEnvironmentFeature {
    @ObservableState
    struct State: Equatable {
        var bootstrapStatus: [UUID: Bool] = [:]
        var lastError: WorkflowErrorEvent?
    }

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .delegate(.progress(event)):
                state.bootstrapStatus[event.instanceId] = event.isActive
                if event.isActive {
                    state.lastError = nil
                }
                return .none

            case let .delegate(.error(event)):
                state.bootstrapStatus[event.instanceId] = false
                state.lastError = event
                return .none
            }
        }
    }
}

@Reducer
struct WorkflowLLMFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: WorkflowErrorEvent] = [:]
        var modelsByInstance: [UUID: [String]] = [:]
        var selectedModelByInstance: [UUID: String?] = [:]
        var providerReadyByInstance: [UUID: WorkflowLLMProviderReadyPayload] = [:]
        var serverBackedByInstance: [UUID: WorkflowLLMServerBackedPayload] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case event(WorkflowLLMDelegateEvent)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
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
                case let .modelsListed(payload):
                    state.modelsByInstance[payload.instanceId] = payload.models

                case let .modelSelected(payload):
                    state.selectedModelByInstance[payload.instanceId] = payload.modelId

                case let .providerReady(payload):
                    state.providerReadyByInstance[payload.instanceId] = payload

                case let .serverBackedConfigured(payload):
                    state.serverBackedByInstance[payload.instanceId] = payload
                }
                return .none
            }
        }
    }
}

@Reducer
struct WorkflowTTSFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: WorkflowErrorEvent] = [:]
        var languagesByInstance: [UUID: [String]] = [:]
        var voicesByInstance: [UUID: [TTSVoice]] = [:]
        var languageSelectionByInstance: [UUID: String?] = [:]
        var voiceSelectionByInstance: [UUID: String?] = [:]
        var validationByInstance: [UUID: WorkflowTTSValidationPayload] = [:]
    }

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case event(WorkflowTTSDelegateEvent)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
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
                case let .languagesListed(payload):
                    state.languagesByInstance[payload.instanceId] = payload.languages

                case let .voicesListed(payload):
                    state.voicesByInstance[payload.instanceId] = payload.voices

                case let .languageSelected(payload):
                    state.languageSelectionByInstance[payload.instanceId] = payload.languageCode

                case let .voiceSelected(payload):
                    state.voiceSelectionByInstance[payload.instanceId] = payload.voiceID

                case let .selectionValidated(payload):
                    state.validationByInstance[payload.instanceId] = payload
                }
                return .none
            }
        }
    }
}

@Reducer
struct WorkflowSTTFeature {
    @ObservableState
    struct State: Equatable {
        var progressByInstance: [UUID: Bool] = [:]
        var errorsByInstance: [UUID: WorkflowErrorEvent] = [:]
        var modelSupportByInstance: [UUID: STTModelSupport] = [:]
        var validationByInstance: [UUID: WorkflowSTTValidationPayload] = [:]
        var downloadsByInstance: [UUID: WorkflowSTTDownloadSnapshot] = [:]
        var deletions: Set<UUID> = []
    }

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case event(WorkflowSTTDelegateEvent)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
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
                case let .modelSupportLoaded(payload):
                    state.modelSupportByInstance[payload.instanceId] = payload.support

                case let .selectionValidated(payload):
                    state.validationByInstance[payload.instanceId] = payload

                case let .downloadStarted(payload):
                    state.downloadsByInstance[payload.instanceId] = WorkflowSTTDownloadSnapshot(
                        isActive: true,
                        fraction: 0,
                        installedSize: nil
                    )

                case let .downloadProgress(payload):
                    var snapshot = state.downloadsByInstance[payload.instanceId, default: WorkflowSTTDownloadSnapshot(isActive: true, fraction: 0, installedSize: nil)]
                    snapshot.isActive = true
                    snapshot.fraction = payload.fraction
                    state.downloadsByInstance[payload.instanceId] = snapshot

                case let .downloadFinished(payload):
                    var snapshot = state.downloadsByInstance[payload.instanceId, default: WorkflowSTTDownloadSnapshot(isActive: false, fraction: 1, installedSize: payload.installedSize)]
                    snapshot.isActive = false
                    snapshot.fraction = 1
                    snapshot.installedSize = payload.installedSize
                    state.downloadsByInstance[payload.instanceId] = snapshot

                case let .downloadCancelled(payload):
                    var snapshot = state.downloadsByInstance[payload.instanceId, default: WorkflowSTTDownloadSnapshot(isActive: false, fraction: nil, installedSize: nil)]
                    snapshot.isActive = false
                    state.downloadsByInstance[payload.instanceId] = snapshot

                case let .modelDeleted(payload):
                    state.deletions.insert(payload.instanceId)
                    state.downloadsByInstance[payload.instanceId] = nil
                }
                return .none
            }
        }
    }
}

struct WorkflowSTTDownloadSnapshot: Equatable, Sendable {
    var isActive: Bool
    var fraction: Double?
    var installedSize: Int64?
}
