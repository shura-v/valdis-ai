//
//  WorkflowRuntimeInventory.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import Foundation

struct WorkflowRuntimeInventory: Sendable {
    var intents: [Intent]
    var events: [WorkflowRuntimeEventKind]

    static let snapshot = WorkflowRuntimeInventory(
        intents: WorkflowRuntimeInventory.makeIntents(),
        events: WorkflowRuntimeEventKind.allCases
    )
}

extension WorkflowRuntimeInventory {
    struct Intent: Equatable, Sendable {
        var capability: WorkflowRuntimeCapability
        var intent: WorkflowRuntimeIntent
        var dependencies: [WorkflowRuntimeDependency]
        var sessionCalls: [String]
        var storageInteractions: [String]
        var events: [WorkflowRuntimeEventKind]
        var notes: [String]
    }
}

enum WorkflowRuntimeCapability: String, CaseIterable, Sendable {
    case environment
    case llm
    case tts
    case stt
    case realtimeServer
}

enum WorkflowRuntimeIntent: Sendable, Equatable {
    case environmentBootstrapSelections
    case llmListModels
    case llmSelectModel
    case llmProbeProvider
    case llmConfigureProvider
    case llmConfigureServerBacked
    case ttsListVoices
    case ttsSelectLanguage
    case ttsSelectVoice
    case ttsApplySelection
    case ttsValidateSelection
    case sttLoadModelSupport
    case sttApplySelection
    case sttValidateSelection
    case sttDownloadModel
    case sttDeleteModel
    case realtimeServer(ServerIntentKind)
}

enum ServerIntentKind: Sendable, Equatable {
    case reconfigure
    case startLocal
    case stopLocal
}

enum WorkflowRuntimeDependency: String, CaseIterable, Sendable {
    case storage
    case sessionFactory
    case selectionBootstrapper
    case secretRepo
    case appleTTSProvider
    case realtimeServerRunner
}

enum WorkflowRuntimeEventKind: String, CaseIterable, Sendable {
    case progress
    case error
    case llmModelsListed
    case llmModelSelected
    case llmProviderReady
    case llmServerBackedConfigured
    case ttsLanguagesListed
    case ttsVoicesListed
    case ttsLanguageSelected
    case ttsVoiceSelected
    case ttsSelectionValidated
    case sttModelSupportLoaded
    case sttSelectionValidated
    case sttDownloadStarted
    case sttDownloadProgress
    case sttDownloadFinished
    case sttDownloadCancelled
    case sttModelDeleted
    case realtimeServerStatus
}

private extension WorkflowRuntimeInventory {
    static func makeIntents() -> [Intent] {
        [
            Intent(
                capability: .environment,
                intent: .environmentBootstrapSelections,
                dependencies: [.selectionBootstrapper, .storage],
                sessionCalls: [],
                storageInteractions: ["SelectionBootstrapper.bootstrapSelectionsIfNeeded"],
                events: [],
                notes: ["Seeds persisted selections on launch"]
            ),
            Intent(
                capability: .llm,
                intent: .llmListModels,
                dependencies: [.sessionFactory],
                sessionCalls: ["ProviderSession.listModels"],
                storageInteractions: [],
                events: [.progress, .llmModelsListed],
                notes: ["Resolves provider session with optional inline secret override"]
            ),
            Intent(
                capability: .llm,
                intent: .llmSelectModel,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["Storage.applySelection(.llm)"],
                events: [.llmModelSelected],
                notes: ["Clears params prior to persisting"]
            ),
            Intent(
                capability: .llm,
                intent: .llmProbeProvider,
                dependencies: [.sessionFactory, .secretRepo],
                sessionCalls: ["ProviderSession.probeConnection"],
                storageInteractions: [],
                events: [.progress, .llmProviderReady, .error],
                notes: ["Normalises base URL and inspects stored secrets"]
            ),
            Intent(
                capability: .llm,
                intent: .llmConfigureProvider,
                dependencies: [.sessionFactory, .storage, .secretRepo],
                sessionCalls: ["ProviderSession.probeConnection"],
                storageInteractions: ["ProviderInstanceRepo.edit", "Storage.applySelection(.llm)", "ProviderInstanceRepo.snapshot"],
                events: [.progress, .llmProviderReady, .error],
                notes: ["Supports inline secret override semantics"]
            ),
            Intent(
                capability: .llm,
                intent: .llmConfigureServerBacked,
                dependencies: [.sessionFactory, .storage],
                sessionCalls: ["ProviderSession.probeConnection"],
                storageInteractions: ["ProviderInstanceRepo.edit", "Storage.applySelection(.llm)", "ProviderInstanceRepo.snapshot"],
                events: [.progress, .llmServerBackedConfigured, .error],
                notes: ["Restores previous endpoint on failure"]
            ),
            Intent(
                capability: .tts,
                intent: .ttsListVoices,
                dependencies: [.sessionFactory, .appleTTSProvider],
                sessionCalls: ["ProviderSession.listVoices"],
                storageInteractions: [],
                events: [.progress, .ttsLanguagesListed, .ttsVoicesListed, .error],
                notes: ["Invalidates Apple cache when force refreshing"]
            ),
            Intent(
                capability: .tts,
                intent: .ttsSelectLanguage,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["Storage.applySelection(.tts)"],
                events: [.ttsLanguageSelected],
                notes: ["Clears stored params"]
            ),
            Intent(
                capability: .tts,
                intent: .ttsSelectVoice,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["Storage.applySelection(.tts)"],
                events: [.ttsVoiceSelected],
                notes: ["Clears params when deselecting voices"]
            ),
            Intent(
                capability: .tts,
                intent: .ttsApplySelection,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["Storage.applySelection(.tts)"],
                events: [.ttsLanguageSelected, .ttsVoiceSelected],
                notes: ["Persists language and voice in one transaction"]
            ),
            Intent(
                capability: .tts,
                intent: .ttsValidateSelection,
                dependencies: [],
                sessionCalls: [],
                storageInteractions: [],
                events: [.ttsSelectionValidated],
                notes: ["Pure validation"]
            ),
            Intent(
                capability: .stt,
                intent: .sttLoadModelSupport,
                dependencies: [.sessionFactory],
                sessionCalls: ["ProviderSession.loadModelSupport"],
                storageInteractions: [],
                events: [.progress, .sttModelSupportLoaded, .error],
                notes: ["Strips credentials before resolving session"]
            ),
            Intent(
                capability: .stt,
                intent: .sttApplySelection,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["Storage.applySelection(.stt)"],
                events: [],
                notes: ["Fire-and-forget write"]
            ),
            Intent(
                capability: .stt,
                intent: .sttValidateSelection,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["InstallableResourceRepo.getLocalUrl"],
                events: [.sttSelectionValidated],
                notes: ["Computes installed size"]
            ),
            Intent(
                capability: .stt,
                intent: .sttDownloadModel,
                dependencies: [.sessionFactory, .storage],
                sessionCalls: ["ProviderSession.download"],
                storageInteractions: ["InstallableResourceRepo.edit"],
                events: [.sttDownloadStarted, .sttDownloadProgress, .sttDownloadFinished, .sttSelectionValidated, .sttDownloadCancelled, .error],
                notes: ["Cancellations emit downloadCancelled"]
            ),
            Intent(
                capability: .stt,
                intent: .sttDeleteModel,
                dependencies: [.storage],
                sessionCalls: [],
                storageInteractions: ["InstallableResourceRepo.delete"],
                events: [.sttModelDeleted, .sttSelectionValidated],
                notes: ["Always revalidates after deletion"]
            ),
            Intent(
                capability: .realtimeServer,
                intent: .realtimeServer(.reconfigure),
                dependencies: [.realtimeServerRunner],
                sessionCalls: ["RealtimeServerWorkflowRunner.run"],
                storageInteractions: ["AppSettings"],
                events: [.realtimeServerStatus],
                notes: ["Reconfigures enablement + port on the main actor"]
            ),
            Intent(
                capability: .realtimeServer,
                intent: .realtimeServer(.startLocal),
                dependencies: [.realtimeServerRunner],
                sessionCalls: ["RealtimeServerWorkflowRunner.run"],
                storageInteractions: ["AppSettings"],
                events: [.realtimeServerStatus],
                notes: ["Restarts embedded server and mirrors status transitions"]
            ),
            Intent(
                capability: .realtimeServer,
                intent: .realtimeServer(.stopLocal),
                dependencies: [.realtimeServerRunner],
                sessionCalls: ["RealtimeServerWorkflowRunner.run"],
                storageInteractions: ["AppSettings"],
                events: [.realtimeServerStatus],
                notes: ["Stops embedded server and reflects failures"]
            )
        ]
    }
}
