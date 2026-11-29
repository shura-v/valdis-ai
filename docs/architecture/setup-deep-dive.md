# Setup Runtime Deep Dive (November 2025)

This note captures how the setup stack behaves today, starting from the moment the user launches the app and ending with readiness badges in `SetupTabs`. It complements `docs/architecture/setup.md` by focusing on the shared stores (`CapabilityStore`, `SetupAggregator`, `SessionStateFeature`) and the path settings take on their way to the capability session registry.

## 1. App Launch → Shared Stores

1. `ValdisApp` bootstraps storage (`Storage` + SwiftData `ModelContainer`) and wires global dependencies (`Valdis/ValdisApp.swift:286`).
2. `SelectionFeature` gates the SwiftUI scene. It runs `SelectionBootstrapper` exactly once so every capability has a persisted selection before UI appears (`Valdis/Features/Selection/SelectionFeature.swift` + `Valdis/Core/Composition/SelectionBootstrapper.swift`).
3. The app creates two long-lived stores and calls `.task` on each right away:
   - `SessionStateFeature` observes live `SessionState` objects from `CapabilitySessionsClient`.
   - `CapabilityStore` watches SwiftData (`RoleSelectionRepo`, `ProviderInstanceRepo`, `InstallableResourceRepo`) and caches the latest selection/provider/installable tuple per capability, emitting `CapabilityEvents.roleSelectionUpdated` / `.installableUpdated` whenever records change.
4. `SetupAggregatorClient.live` spins up a dedicated actor with those dependencies plus `StorageInstallablesClient` and the live `AppSettings` store. `ValdisApp` stores the client in `AppDependencies` so any reducer can start/stop or subscribe to readiness snapshots.

At this point the UI renders only after selections are hydrated and all observers (stores + aggregator) are running, so subsequent updates travel through a single, predictable pipeline.

## 2. Storage → Capability Session Registry

1. Setup reducers (`CapabilitySetupFeature`, `HttpConnectionsFeature`, `HttpConnectionEditorFeature`, `LLMSelectionFeature`, etc.) never touch the registry. They persist settings through `StorageSelectionClient` / `StorageProviderInstancesClient` / `HttpConnectionRepo`. `HttpConnectionRepo` stores HTTP `ProviderInstance` rows with `LlmAPIType` in SwiftData. For API keys, `SecretClient.live` calls `SecItemCopyMatching`, `SecItemAdd` and `SecItemDelete` directly; it uses `SecretRepo.shared.namespacedAccount(for:)` only to build the Keychain account name. Every “Save” ends up as either:
   - A new/updated `ProviderInstance`.
   - A new/updated `RoleSelection` row with `instanceId`, `resourceID`, and serialized params.
2. `CapabilityStore` subscribes to those repos with `replayCurrent: true`, so it receives the initial snapshot and every subsequent change.
3. `CapabilitySessionRegistry` attaches to `StorageSelectionClient.observe(capability, replayCurrent: true)` for every capability. Each incoming `RoleSelectionRecord` is resolved through `StorageProviderInstancesClient` and fed into `ensureSession(for:)`, so storage remains the only authority and no extra dedupe layer sits between setup and the registry. Provider edits flow through the same observer and trigger reconnects automatically.
4. Manual refresh buttons (LLM/Whisper/TTS “Refresh” actions) call `CapabilitySessionsClient.refreshInventory` to re-run the handshake without rebuilding the transport. All other reconnects happen because storage changed.
5. As soon as the registry publishes the new session, `CapabilitySessionsClient.observe(.capability)` streams the updated `SessionState` to `SessionStateFeature` and to `SetupAggregator`.

Because storage is the single writer, “settings → registry” is monotonic: no view talks to the registry directly, and every session change can be traced back to a SwiftData mutation.

## 3. SetupAggregator Responsibilities

`SetupAggregator` lives in `Valdis/Features/Setup/Health/SetupAggregator.swift`. It keeps a cached `Snapshot` of `CapabilityChannels` keyed by `SetupHealthCheckKind` (`.llm`, `.stt`, `.tts`) and exposes:

- `start()` / `stop()` – reference-counted lifecycle hooks so multiple clients can reuse the same actor without double-starting observers.
- `subscribe()` – `AsyncStream<Snapshot>` emitter that immediately yields the cached snapshot, then pushes diffs whenever any channel changes.
- `currentSnapshot()` – synchronous access for reducers that just need to read the last computed state.

Internally the actor:

1. Subscribes to `CapabilitySessionsClient.observe(.capability)` for every capability and caches the most recent `SessionState`.
2. Listens to `CapabilityEvents` so it refreshes channels whenever selections or installables change.
3. Pulls installable sizes/paths via `StorageInstallablesClient` to verify Whisper downloads.
4. Watches the live `AppSettings` store to detect language changes and recompute STT/TTS mismatches immediately.

Whenever any of those inputs change, `SetupAggregator.refresh(kind:)` rebuilds the `CapabilityChannels` and updates `cachedSnapshot` before fanning out the new value to every subscriber.

## 4. Channel Computation Rules

`SetupAggregator.makeChannels` runs capability-specific logic that mirrors the old `SetupValidityFeature` without requiring each reducer to duplicate it:

- **LLM** (`SetupAggregator.deriveLLMStatus`)
  - A missing `entry.selection` returns `.missing("Model not selected")` for every provider, including when server settings are enabled.
  - If `entry.provider?.kind == .serverBacked` and `useServerInferenceSettingsForServerBacked` is enabled, the model ID and inventory are ignored. A failed session returns `.unavailable`; every other case, including a nil session, returns `.ok` with no resource ID.
  - With local settings (`.http`, `.apple`, or `.serverBacked`), a missing or empty `selection.resourceID` returns `.missing("Model not selected")`; a missing `entry.provider` returns `.missing("Provider unavailable")`. Once both are present:
    - A nil session returns `.ok` with the selected resource ID. A failed session or a non-nil session provider whose ID differs from `selection.instanceId` returns `.unavailable`.
    - Other non-connected phases return `.ok`. A connected session must have the matching provider (`.unavailable` otherwise) and the selected model in `session.inventory` (`.missing("Model unavailable")` otherwise). `llmLanguageMismatchStatus` then determines whether to return `.languageMismatch` or `.ok`.

- **STT (Whisper)**  
  - Ensures a resource is selected and the session/provider match.  
  - Requires the session to be connected and the resource to exist in `session.inventory`.  
  - Verifies the downloaded file exists via `StorageInstallablesClient.localURL` and `url.size() > 0`.  
  - Enforces AppSettings language support by comparing the normalized language to `session.supportedLanguages`.

- **TTS (Apple)**  
  - Extracts the chosen voice ID (`TTSParams.voiceID` or `selection.resourceID`).  
  - Requires a connected session whose provider matches the selection.  
  - Validates the voice exists in `session.inventory`.  
  - Enforces AppSettings language compatibility as well as voice-language vs global-language parity; mismatches emit `.languageMismatch`.

Every channel stores the raw `SessionState` alongside the computed `resource` status so downstream consumers can access phase/failure metadata without re-subscribing to capability sessions.

## 5. Event Triggers & Propagation

| User / system action | Storage change | Registry reaction | Aggregator inputs | Channel impact |
| --- | --- | --- | --- | --- |
| Pick different provider instance | `RoleSelection` row updated with new `instanceId` | `CapabilitySessionRegistry` reconnects that capability | `CapabilityStore.selection`, `capabilitySessions.observe` | Channel resets to `.unavailable` until the session reports `.connected`, then revalidates inventory. |
| Edit provider credentials / base URL | `ProviderInstance` row mutated | Registry observes the diff via `StorageProviderInstancesClient.observe` and reconnects automatically | `CapabilityStore.providers`, `capabilitySessions.observe` | Same as above; session mismatch errors surface until the new connection stabilizes. |
| Change resource/model/voice | `RoleSelection.resourceID` / params updated | Registry keeps the existing connection (selection changed only within the provider) | `CapabilityStore.selection` | Aggregator reruns inventory/installable checks and flips to `.ok` or `.missing` accordingly. |
| Download / delete installable | `InstallableResource` snapshot stored/removed | Registry unaffected. | `CapabilityEvents.installableUpdated`, installable lookups | STT channel toggles between `.missing("Model not installed")` and `.ok` instantly. |
| App language change | `AppSettings.languageCode` updated | Registry unaffected. | `SetupAggregator` language observer | STT/TTS channels emit `.languageMismatch` with descriptive copy until the user picks a compatible language or voice. |
| Session reconnect / failure | Registry publishes new `SessionState` phase or failure | — | `capabilitySessions.observe` | Channel flips to `.unavailable("Session not connected …")` or surfaces `SessionState.failure` inline. |

## 6. Downstream Consumers

- **InitialSetupFeature** receives `SetupAggregator.Snapshot` updates via `.setupSnapshotUpdated` and calls `updateStepValidity` to gate onboarding steps on `ChannelStatus`.
- **SetupTabsFeature** subscribes to the same stream to derive tab badges, preferred-step selection, and “Continue” gating without touching `CapabilityStore` directly.
- **SetupHealthCheckFeature** simply renders the aggregator snapshot, so diagnostics never drift from what the tabs/onboarding see.
- **ChatAudioFeature** listens for `.setupSnapshotUpdated` events scoped to `.stt` and disables recording (or shows “Open Setup”) whenever STT readiness is not `.ok`.
- **Future surfaces** (e.g. toolbar banners, diagnostics overlays) can reuse the client without inventing new validity reducers—`SetupAggregator` already performs every check we care about.

With this shared pipeline every setup surface reacts to the same chain of events: storage mutation → capability store / session registry → `SetupAggregator` → UI snapshot. The removal of `SetupSessionsClient` and `SetupValidityFeature` eliminated duplicate observers and kept readiness logic behind a single dependency.
