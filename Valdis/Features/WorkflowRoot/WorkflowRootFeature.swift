//
//  WorkflowRootFeature.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WorkflowRootFeature {
    @ObservableState
    struct State: Equatable {
        var environment = WorkflowEnvironmentFeature.State()
        var llm = WorkflowLLMFeature.State()
        var tts = WorkflowTTSFeature.State()
        var stt = WorkflowSTTFeature.State()
        var realtimeServer = WorkflowRealtimeServerFeature.State()
        var legacy = WorkflowLegacyBridgeFeature.State()
    }

    @CasePathable
    enum Action: Equatable {
        case environment(WorkflowEnvironmentFeature.Action)
        case llm(WorkflowLLMFeature.Action)
        case tts(WorkflowTTSFeature.Action)
        case stt(WorkflowSTTFeature.Action)
        case realtimeServer(WorkflowRealtimeServerFeature.Action)
        case legacy(WorkflowLegacyBridgeFeature.Action)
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

    var body: some ReducerOf<Self> {
        Scope(state: \State.environment, action: \Action.environment) { WorkflowEnvironmentFeature() }
        Scope(state: \State.llm, action: \Action.llm) { WorkflowLLMFeature() }
        Scope(state: \State.tts, action: \Action.tts) { WorkflowTTSFeature() }
        Scope(state: \State.stt, action: \Action.stt) { WorkflowSTTFeature() }
        Scope(state: \State.realtimeServer, action: \Action.realtimeServer) { WorkflowRealtimeServerFeature() }
        Scope(state: \State.legacy, action: \Action.legacy) { WorkflowLegacyBridgeFeature() }

        Reduce { _, _ in
            .none
        }
    }
}

struct WorkflowProgressEvent: Equatable, Sendable {
    var instanceId: UUID
    var isActive: Bool
}

struct WorkflowErrorEvent: Equatable, Sendable {
    var instanceId: UUID
    var message: String
}

@CasePathable
enum WorkflowLLMDelegateEvent: Equatable, Sendable {
    case modelsListed(WorkflowLLMModelsPayload)
    case modelSelected(WorkflowLLMModelSelectionPayload)
    case providerReady(WorkflowLLMProviderReadyPayload)
    case serverBackedConfigured(WorkflowLLMServerBackedPayload)
}

struct WorkflowLLMModelsPayload: Equatable, Sendable {
    var instanceId: UUID
    var models: [String]
}

struct WorkflowLLMModelSelectionPayload: Equatable, Sendable {
    var instanceId: UUID
    var modelId: String?
}

struct WorkflowLLMProviderReadyPayload: Equatable, Sendable {
    var instanceId: UUID
    var baseURL: String
    var keychainRef: String
    var hasStoredSecret: Bool
}

struct WorkflowLLMServerBackedPayload: Equatable, Sendable {
    var instanceId: UUID
    var baseURL: String
}

@CasePathable
enum WorkflowTTSDelegateEvent: Equatable, Sendable {
    case languagesListed(WorkflowTTSLanguagesPayload)
    case voicesListed(WorkflowTTSVoicesPayload)
    case languageSelected(WorkflowTTSLanguageSelectionPayload)
    case voiceSelected(WorkflowTTSVoiceSelectionPayload)
    case selectionValidated(WorkflowTTSValidationPayload)
}

struct WorkflowTTSLanguagesPayload: Equatable, Sendable {
    var instanceId: UUID
    var languages: [String]
}

struct WorkflowTTSVoicesPayload: Equatable, Sendable {
    var instanceId: UUID
    var voices: [TTSVoice]
}

struct WorkflowTTSLanguageSelectionPayload: Equatable, Sendable {
    var instanceId: UUID
    var languageCode: String?
}

struct WorkflowTTSVoiceSelectionPayload: Equatable, Sendable {
    var instanceId: UUID
    var voiceId: String?
}

struct WorkflowTTSValidationPayload: Equatable, Sendable {
    var instanceId: UUID
    var isValid: Bool
}

@CasePathable
enum WorkflowSTTDelegateEvent: Equatable, Sendable {
    case modelSupportLoaded(WorkflowSTTModelSupportPayload)
    case selectionValidated(WorkflowSTTValidationPayload)
    case downloadStarted(WorkflowSTTDownloadLifecyclePayload)
    case downloadProgress(WorkflowSTTDownloadProgressPayload)
    case downloadFinished(WorkflowSTTDownloadCompletionPayload)
    case downloadCancelled(WorkflowSTTDownloadLifecyclePayload)
    case modelDeleted(WorkflowSTTModelDeletionPayload)
}

struct WorkflowSTTModelSupportPayload: Equatable, Sendable {
    var instanceId: UUID
    var support: STTModelSupport
}

struct WorkflowSTTValidationPayload: Equatable, Sendable {
    var instanceId: UUID
    var installedSize: Int64
    var isValid: Bool
}

struct WorkflowSTTDownloadLifecyclePayload: Equatable, Sendable {
    var instanceId: UUID
}

struct WorkflowSTTDownloadProgressPayload: Equatable, Sendable {
    var instanceId: UUID
    var fraction: Double
}

struct WorkflowSTTDownloadCompletionPayload: Equatable, Sendable {
    var instanceId: UUID
    var installedSize: Int64
}

struct WorkflowSTTModelDeletionPayload: Equatable, Sendable {
    var instanceId: UUID
}

@CasePathable
enum WorkflowRealtimeServerDelegateEvent: Equatable, Sendable {
    case statusChanged(WorkflowRealtimeServerStatusPayload)
}

struct WorkflowRealtimeServerStatusPayload: Equatable, Sendable {
    var instanceId: UUID
    var status: RealtimeServerWorkflowStatus
}
