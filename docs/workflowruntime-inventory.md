# WorkflowRuntime Intent Inventory

This document captures the current surface area of `WorkflowRuntime` to guide the migration
to a reducer-driven architecture. Each table row corresponds to a concrete `AppIntent`
case the runtime handles today. The goal is to make subsequent phases mechanical by
spelling out dependencies, storage interaction, and emitted runtime events up front.

## Legend

- **Capability** – High-level workflow family that owns the intent.
- **Intent** – Concrete enum case handled by `WorkflowRuntime`.
- **Dependencies** – Runtime collaborators required to fulfil the request.
- **Session calls** – Transport or provider API usage.
- **Storage** – Persistence mutations or reads.
- **Events** – `RuntimeEvent` payloads emitted back to features.
- **Notes** – Additional behaviour that future reducers must honour.

## Environment bootstrap

| Capability | Intent | Dependencies | Session calls | Storage | Events | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| environment | `AppIntent.initEnvironment(.bootstrapSelections)` | `SelectionBootstrapper`, `Storage` | – | `SelectionBootstrapper.bootstrapSelectionsIfNeeded()` | – | Idempotently seeds persisted selections when the app launches. |

## LLM capability

| Capability | Intent | Dependencies | Session calls | Storage | Events | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| llm | `AppIntent.llm(.listModels)` | `SessionFactory` | `ProviderSession.listModels()` | – | `progress(start/stop)`, `llmModelsListed` | Respects inline credentials override logic inside `resolveLLMSession`. |
| llm | `AppIntent.llm(.selectModel)` | `Storage` | – | `Storage.applySelection(.llm)` | `llmModelSelected` | Clears cached params before persisting. |
| llm | `AppIntent.llm(.probeProvider)` | `SessionFactory`, `SecretRepo` | `ProviderSession.probeConnection()` | – | `progress(start/stop)`, `llmProviderReady`, `error` | Normalises URLs before probing and preserves stored secrets. |
| llm | `AppIntent.llm(.configureProvider)` | `SessionFactory`, `Storage`, `SecretRepo` | `ProviderSession.probeConnection()` | `ProviderInstanceRepo.edit`, `Storage.applySelection(.llm)`, `ProviderInstanceRepo.snapshot` | `progress(start/stop)`, `llmProviderReady`, `error` | Allows inline secret override (`nil` keep, `""` clear). |
| llm | `AppIntent.llm(.configureServerBacked)` | `SessionFactory`, `Storage` | `ProviderSession.probeConnection()` | `ProviderInstanceRepo.edit`, `Storage.applySelection(.llm)`, `ProviderInstanceRepo.snapshot` | `progress(start/stop)`, `llmServerBackedConfigured`, `error` | Restores previous endpoint on failure. |

## TTS capability

| Capability | Intent | Dependencies | Session calls | Storage | Events | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| tts | `AppIntent.tts(.listVoices)` | `SessionFactory`, `AppleTTSProvider` | `ProviderSession.listVoices()` | – | `progress(start/stop)`, `ttsLanguagesListed`, `ttsVoicesListed`, `error` | Invalidates on-device cache when force-refreshing Apple voices. |
| tts | `AppIntent.tts(.selectLanguage)` | `Storage` | – | `Storage.applySelection(.tts)` | `ttsLanguageSelected` | Clears stored params so the next voice selection rehydrates. |
| tts | `AppIntent.tts(.selectVoice)` | `Storage` | – | `Storage.applySelection(.tts)` | `ttsVoiceSelected` | Clears params when voice deselects, persists params otherwise. |
| tts | `AppIntent.tts(.applySelection)` | `Storage` | – | `Storage.applySelection(.tts)` | `ttsLanguageSelected`, `ttsVoiceSelected` | Persists language and voice in a single transaction. |
| tts | `AppIntent.tts(.validateSelection)` | – | – | – | `ttsSelectionValidated` | Pure validation – no IO. |

## STT capability

| Capability | Intent | Dependencies | Session calls | Storage | Events | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| stt | `AppIntent.stt(.loadModelSupport)` | `SessionFactory` | `ProviderSession.loadModelSupport()` | – | `progress(start/stop)`, `sttModelSupportLoaded`, `error` | Credentials stripped before resolving the session. |
| stt | `AppIntent.stt(.applySelection)` | `Storage` | – | `Storage.applySelection(.stt)` | – | Fire-and-forget write – UI reacts via repositories. |
| stt | `AppIntent.stt(.validateSelection)` | `Storage` | – | `InstallableResourceRepo.getLocalUrl` | `sttSelectionValidated` | Reads disk usage to determine validity. |
| stt | `AppIntent.stt(.downloadModel)` | `SessionFactory`, `Storage` | `ProviderSession.download(onProgress:)` | `InstallableResourceRepo.edit` | `sttDownloadStarted`, `sttDownloadProgress`, `sttDownloadFinished`, `sttSelectionValidated`, `sttDownloadCancelled`, `error` | Cancels propagate as `.sttDownloadCancelled`. |
| stt | `AppIntent.stt(.deleteModel)` | `Storage` | – | `InstallableResourceRepo.delete` | `sttModelDeleted`, `sttSelectionValidated` | Always emits validation event after deletion. |

## Realtime server orchestration

| Capability | Intent | Dependencies | Session calls | Storage | Events | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| realtime-server | `AppIntent.server(_)` | `RealtimeServerWorkflowRunner` | `RealtimeServerWorkflowRunner.run(intent:)` | `AppSettings` (mutated inside runner) | `realtimeServerStatus` | Runner owns the asynchronous stream; runtime relays events verbatim. |

## Event taxonomy

`WorkflowRuntime` emits the following `RuntimeEvent` cases today:

- `progress(instanceId:isActive:)`
- `error(instanceId:message:)`
- `llmModelsListed(instanceId:models:)`
- `llmModelSelected(instanceId:modelId:)`
- `llmProviderReady(instanceId:baseURL:keychainRef:hasStoredSecret:)`
- `llmServerBackedConfigured(instanceId:baseURL:)`
- `ttsLanguagesListed(instanceId:languages:)`
- `ttsVoicesListed(instanceId:voices:)`
- `ttsLanguageSelected(instanceId:languageCode:)`
- `ttsVoiceSelected(instanceId:voiceId:)`
- `ttsSelectionValidated(instanceId:isValid:)`
- `sttModelSupportLoaded(instanceId:support:)`
- `sttSelectionValidated(instanceId:installedSize:isValid:)`
- `sttDownloadStarted(instanceId:)`
- `sttDownloadProgress(instanceId:fraction:)`
- `sttDownloadFinished(instanceId:installedSize:)`
- `sttDownloadCancelled(instanceId:)`
- `sttModelDeleted(instanceId:)`
- `realtimeServerStatus(instanceId:status:)`

Future reducer work should preserve this surface area (or introduce typed delegate
cases that cover the same information) so existing SwiftUI features keep receiving
identical updates during the migration.
