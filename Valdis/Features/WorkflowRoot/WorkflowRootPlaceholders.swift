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
                    state.voiceSelectionByInstance[payload.instanceId] = payload.voiceId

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
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case event(WorkflowRealtimeServerDelegateEvent)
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
                case let .statusChanged(payload):
                    state.statusByInstance[payload.instanceId] = payload.status
                }
                return .none
            }
        }
    }
}

@Reducer
struct WorkflowLegacyBridgeFeature {
    @ObservableState
    struct State: Equatable {
        var inflight: IdentifiedArrayOf<WorkflowLegacyRequest> = []
    }

    struct WorkflowLegacyRequest: Equatable, Identifiable, Sendable {
        let id: UUID
        var intent: AppIntent
    }

    @CasePathable
    enum Action: Equatable {
        case run(AppIntent)
        case cancel(UUID)
        case stream(UUID, RuntimeEvent)
        case streamFinished(UUID)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case progress(WorkflowProgressEvent)
        case error(WorkflowErrorEvent)
        case llm(WorkflowLLMDelegateEvent)
        case tts(WorkflowTTSDelegateEvent)
        case stt(WorkflowSTTDelegateEvent)
        case realtimeServer(WorkflowRealtimeServerDelegateEvent)
    }

    @Dependency(\.workflowRuntime) var workflowRuntime

    enum CancelID: Hashable {
        case request(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .run(intent):
                let request = WorkflowLegacyRequest(id: UUID(), intent: intent)
                state.inflight.updateOrAppend(request)
                let runtime = workflowRuntime

                return .run { send in
                    let stream = await runtime.run(intent)
                    for await event in stream {
                        await send(.stream(request.id, event))
                    }
                    await send(.streamFinished(request.id))
                }
                .cancellable(id: CancelID.request(request.id), cancelInFlight: true)

            case let .cancel(id):
                state.inflight.remove(id: id)
                return .cancel(id: CancelID.request(id))

            case let .stream(id, event):
                return .send(.delegate(Self.translate(event)))

            case let .streamFinished(id):
                state.inflight.remove(id: id)
                return .none

            case .delegate:
                return .none
            }
        }
    }

    private static func translate(_ event: RuntimeEvent) -> DelegateAction {
        switch event {
        case let .progress(instanceId, isActive):
            return .progress(WorkflowProgressEvent(instanceId: instanceId, isActive: isActive))

        case let .error(instanceId, message):
            return .error(WorkflowErrorEvent(instanceId: instanceId, message: message))

        case let .llmModelsListed(instanceId, models):
            return .llm(.modelsListed(WorkflowLLMModelsPayload(instanceId: instanceId, models: models)))

        case let .llmModelSelected(instanceId, modelId):
            return .llm(.modelSelected(WorkflowLLMModelSelectionPayload(instanceId: instanceId, modelId: modelId)))

        case let .llmProviderReady(instanceId, baseURL, keychainRef, hasStoredSecret):
            return .llm(
                .providerReady(
                    WorkflowLLMProviderReadyPayload(
                        instanceId: instanceId,
                        baseURL: baseURL,
                        keychainRef: keychainRef,
                        hasStoredSecret: hasStoredSecret
                    )
                )
            )

        case let .llmServerBackedConfigured(instanceId, baseURL):
            return .llm(.serverBackedConfigured(WorkflowLLMServerBackedPayload(instanceId: instanceId, baseURL: baseURL)))

        case let .ttsLanguagesListed(instanceId, languages):
            return .tts(.languagesListed(WorkflowTTSLanguagesPayload(instanceId: instanceId, languages: languages)))

        case let .ttsVoicesListed(instanceId, voices):
            return .tts(.voicesListed(WorkflowTTSVoicesPayload(instanceId: instanceId, voices: voices)))

        case let .ttsLanguageSelected(instanceId, languageCode):
            return .tts(.languageSelected(WorkflowTTSLanguageSelectionPayload(instanceId: instanceId, languageCode: languageCode)))

        case let .ttsVoiceSelected(instanceId, voiceId):
            return .tts(.voiceSelected(WorkflowTTSVoiceSelectionPayload(instanceId: instanceId, voiceId: voiceId)))

        case let .ttsSelectionValidated(instanceId, isValid):
            return .tts(.selectionValidated(WorkflowTTSValidationPayload(instanceId: instanceId, isValid: isValid)))

        case let .sttModelSupportLoaded(instanceId, support):
            return .stt(.modelSupportLoaded(WorkflowSTTModelSupportPayload(instanceId: instanceId, support: support)))

        case let .sttSelectionValidated(instanceId, installedSize, isValid):
            return .stt(
                .selectionValidated(
                    WorkflowSTTValidationPayload(
                        instanceId: instanceId,
                        installedSize: installedSize,
                        isValid: isValid
                    )
                )
            )

        case let .sttDownloadStarted(instanceId):
            return .stt(.downloadStarted(WorkflowSTTDownloadLifecyclePayload(instanceId: instanceId)))

        case let .sttDownloadProgress(instanceId, fraction):
            return .stt(.downloadProgress(WorkflowSTTDownloadProgressPayload(instanceId: instanceId, fraction: fraction)))

        case let .sttDownloadFinished(instanceId, installedSize):
            return .stt(.downloadFinished(WorkflowSTTDownloadCompletionPayload(instanceId: instanceId, installedSize: installedSize)))

        case let .sttDownloadCancelled(instanceId):
            return .stt(.downloadCancelled(WorkflowSTTDownloadLifecyclePayload(instanceId: instanceId)))

        case let .sttModelDeleted(instanceId):
            return .stt(.modelDeleted(WorkflowSTTModelDeletionPayload(instanceId: instanceId)))

        case let .realtimeServerStatus(instanceId, status):
            return .realtimeServer(
                .statusChanged(WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: status))
            )
        }
    }
}

struct WorkflowSTTDownloadSnapshot: Equatable, Sendable {
    var isActive: Bool
    var fraction: Double?
    var installedSize: Int64?
}
