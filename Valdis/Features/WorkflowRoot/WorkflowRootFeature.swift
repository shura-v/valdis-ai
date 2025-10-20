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
        var settings = WorkflowSettingsFeature.State()
        var llm = WorkflowLLMFeature.State()
        var tts = WorkflowTTSFeature.State()
        var stt = WorkflowSTTFeature.State()
        var realtimeServer = WorkflowRealtimeServerFeature.State()
        var legacy = WorkflowLegacyBridgeFeature.State()
    }

    @CasePathable
    enum Action: Equatable {
        case environment(WorkflowEnvironmentFeature.Action)
        case settings(WorkflowSettingsFeature.Action)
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
        case settings(WorkflowSettingsDelegateEvent)
        case llm(WorkflowLLMDelegateEvent)
        case tts(WorkflowTTSDelegateEvent)
        case stt(WorkflowSTTDelegateEvent)
        case realtimeServer(WorkflowRealtimeServerDelegateEvent)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.environment, action: \.environment) { WorkflowEnvironmentFeature() }
        Scope(state: \.settings, action: \.settings) { WorkflowSettingsFeature() }
        Scope(state: \.llm, action: \.llm) { WorkflowLLMFeature() }
        Scope(state: \.tts, action: \.tts) { WorkflowTTSFeature() }
        Scope(state: \.stt, action: \.stt) { WorkflowSTTFeature() }
        Scope(state: \.realtimeServer, action: \.realtimeServer) { WorkflowRealtimeServerFeature() }
        Scope(state: \.legacy, action: \.legacy) { WorkflowLegacyBridgeFeature() }

        Reduce { state, action in
            switch action {
            case let .legacy(.delegate(legacy)):
                switch legacy {
                case .progress(let p):       return .send(.delegate(.progress(p)))
                case .error(let e):          return .send(.delegate(.error(e)))
                case .llm(let e):            return .send(.delegate(.llm(e)))
                case .tts(let e):            return .send(.delegate(.tts(e)))
                case .stt(let e):            return .send(.delegate(.stt(e)))
                case .realtimeServer(let e): return .send(.delegate(.realtimeServer(e)))
                }

            case let .delegate(.progress(progress)):
                return .merge(
                    .send(.environment(.delegate(.progress(progress)))),
                    .send(.settings(.delegate(.progress(progress)))),
                    .send(.llm(.delegate(.progress(progress)))),
                    .send(.tts(.delegate(.progress(progress)))),
                    .send(.stt(.delegate(.progress(progress)))),
                    .send(.realtimeServer(.delegate(.progress(progress))))
                )

            case let .delegate(.error(error)):
                return .merge(
                    .send(.environment(.delegate(.error(error)))),
                    .send(.settings(.delegate(.failed(error)))),
                    .send(.llm(.delegate(.error(error)))),
                    .send(.tts(.delegate(.error(error)))),
                    .send(.stt(.delegate(.error(error)))),
                    .send(.realtimeServer(.delegate(.error(error))))
                )

            case let .delegate(.settings(event)):
                return .send(.settings(.delegate(event)))

            case let .delegate(.llm(event)):
                return .send(.llm(.delegate(.event(event))))

            case let .delegate(.tts(event)):
                return .send(.tts(.delegate(.event(event))))

            case let .delegate(.stt(event)):
                return .send(.stt(.delegate(.event(event))))

            case let .delegate(.realtimeServer(event)):
                return .send(.realtimeServer(.delegate(.event(event))))

            default:
                return .none
            }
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

extension WorkflowErrorEvent: Error {}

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
