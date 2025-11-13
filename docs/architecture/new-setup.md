# New Setup Runtime Flow (November 2025)

This note captures how the setup stack behaves today, starting from the moment the user launches the app and ending with readiness badges in `SetupTabs`. It complements `docs/architecture/setup.md` by focusing on the shared stores (`SessionStateFeature`, `CapabilityStore`, `SetupValidityFeature`) and the path settings take on their way to the capability session registry.

## 1. App Launch → Shared Stores

1. `ValdisApp` bootstraps storage (`Storage` + SwiftData `ModelContainer`) and wires global dependencies (`Valdis/ValdisApp.swift:286`).
2. `SelectionFeature` gates the SwiftUI scene. It runs `SelectionBootstrapper` exactly once so every capability has a persisted selection before UI appears (`Valdis/Features/Selection/SelectionFeature.swift` + `Valdis/Core/Composition/SelectionBootstrapper.swift`).
3. The app creates three long-lived stores and calls `.task` on each right away:
   - `SessionStateFeature` observes live `SessionState` objects from `CapabilitySessionsClient`.
   - `CapabilityStore` watches SwiftData (`RoleSelectionRepo`, `ProviderInstanceRepo`, `InstallableResourceRepo`) and caches the latest selection/provider/installable tuple per capability.
   - `SetupValidityFeature` consumes the two stores above plus installable lookups to derive `CapabilityValidity` statuses.
4. The stores are injected via `@EnvironmentObject` so every view (Initial setup, settings tabs, health) can consume the same source of truth.

At this point the UI renders only after selections are hydrated and all observers are running, so subsequent updates travel through a single, predictable pipeline.

## 2. Settings → Capability Session Registry

1. Setup reducers (`CapabilitySetupFeature`, `LLMSelectionFeature`, etc.) never touch the registry. They only mutate SwiftData through `StorageSelectionClient` / `StorageProviderInstancesClient`. Every “Save” ends up as either:
   - A new/updated `ProviderInstance`.
   - A new/updated `RoleSelection` row with `instanceId`, `resourceID`, and serialized params.
2. `CapabilityStore` subscribes to those repos with `replayCurrent: true`, so it receives the initial snapshot and every subsequent change.
3. `CapabilitySessionRegistry` attaches to `StorageSelectionClient.observe(capability, replayCurrent: true)` for every capability. Each incoming `RoleSelectionRecord` is resolved through `StorageProviderInstancesClient` and fed straight into `ensureSession(for:)`, so storage remains the only authority and no aggregation/dedupe layer sits between setup and the registry. Provider edits continue to flow through `StorageProviderInstancesClient.observe(capability:)`, which triggers the same reconnect path automatically.
4. Manual refresh buttons (LLM/Whisper/TTS “Refresh” actions) call `CapabilitySessionsClient.refreshInventory` to re-run the handshake without rebuilding the transport. The “Poke” button itself no longer invokes refresh—it relies solely on the storage writes above to trigger a reconnect when needed.
5. As soon as the registry publishes the new session, `CapabilitySessionStateRegistry` pushes an updated `SessionState` into the `capabilitySessions.observe` stream, which `SessionStateFeature` forwards to every consumer.

Because storage is the single writer, “settings → registry” is monotonic: no view talks to the registry directly, and every session change can be traced back to a SwiftData mutation.

## 3. CapabilityStore Responsibilities

`CapabilityStore.State.Entry` holds everything the UI needs for a capability:

| Field | Source | Purpose |
| --- | --- | --- |
| `selection` | `RoleSelectionRepo.observe` | Active provider reference + resource params. |
| `providers` | `ProviderInstanceRepo.observe` | Picker contents and provider snapshot resolution. |
| `provider` | Derived by matching `selection.instanceId` inside `providers`. |
| `installables` | `InstallableResourceRepo.observe` | Downloaded bundles, sizes, provider kind. |

Whenever `selection` or `installables` change the store emits a `CapabilityEvents.roleSelectionUpdated` / `.installableUpdated` notification. `SetupValidityFeature` subscribes to that bus instead of polling each reducer.

## 4. SessionStateFeature Responsibilities

- Subscribes to `CapabilitySessionsClient.observe(capability)` for `.llm`, `.stt`, `.tts`.
- Stores the last `SessionState` per capability (phase, provider snapshot, failure, inventory) and exposes selectors (`sessionState(for:)`).
- Acts as the bridge between the registry and UI. Any session rebuild, reconnect, or failure automatically surfaces through this store.

## 5. SetupValidityFeature Pipeline

When `.task` runs, the reducer:

1. Subscribes to the `SessionStateFeature` store. Every phase/provider change is forwarded via `.sessionStateChanged`.
2. Listens to `CapabilityEvents` so it re-fetches `CapabilityStore.State.entry(for:)` as soon as selections or installables change.
3. For each capability it recomputes `CapabilityValidity.Status`:
   - Require a `RoleSelectionRecord` and matching `ProviderSnapshot`.
   - Require a non-nil `SessionState` whose `provider.id` matches the selection’s `instanceId`.
   - Require `sessionState.phase == .connected`.
   - Then run capability-specific resource checks (see below).
4. Each result is cached in `state.statuses[capability]` and published through the `StoreOf<SetupValidityFeature>`.

Because the reducer always reads the latest `CapabilityStore` entry inside a `@MainActor` block, no extra caching is necessary and every observer sees the same derived value.

## 6. Resource & Installable Validation

Capability-specific rules live in `SetupValidityFeature.deriveStatusAsync`:

- **LLM**  
  - Server-backed instances are considered valid once the session is connected (the Mac server decides the active model).  
  - Local (Ollama) instances require a non-empty `selection.resourceID`. The reducer trusts the registry’s inventory cache to detect missing models later.

- **STT (Whisper)**  
  - Requires a selected resource ID.  
  - Calls `StorageInstallablesClient.localURL(.stt, providerKind, resourceID)` and checks that the file exists and `url.size() > 0`. If the model is missing or truncated the capability is marked `.invalid(.resourceMissing(.sttModel))`.

- **TTS (Apple)**  
  - Requires a selected installable bundle plus a `voiceID` embedded in the serialized params.  
  - If either value is empty the reducer returns `.invalid(.resourceMissing(.voice))`.

These checks run every time the session reconnects, the selection changes, or new installables arrive, so validity toggles immediately when a user downloads or deletes assets.

## 7. Event Triggers & Propagation

| User / system action | Storage change | Registry reaction | Store updates | UI impact |
| --- | --- | --- | --- | --- |
| Pick different provider instance | `RoleSelection` row updated with new `instanceId` | `CapabilitySessionRegistry` observes the new record and reconnects that capability | `CapabilityStore.selection`, `SessionStateFeature` | `SetupValidityFeature` recomputes status; `SetupTabs` jumps to the invalid capability until the new session reports `.connected`. |
| Edit provider credentials / base URL | `ProviderInstance` row mutated | `CapabilitySessionRegistry` observes the diff via `StorageProviderInstancesClient.observe` and reconnects automatically | `CapabilityStore.providers`, `SessionStateFeature` | Same as above; validity flips back to pending until the session reconnects. |
| Change resource/model/voice | `RoleSelection.resourceID` / params updated | No direct registry call (session already connected); capability client reloads inventory once the session reports `.connected` with matching provider. | `CapabilityStore.selection`, `SetupValidityFeature` | LLM local + STT + TTS validity reflect the new selection immediately; STT additionally checks the downloaded file. |
| Download / delete installable | `InstallableResource` snapshot stored/removed | Registry unaffected. | `CapabilityStore.installables` emits `.installableUpdated` | `SetupValidityFeature` rereads installables and re-runs the resource checks. |
| Session reconnect / failure | Registry publishes new `SessionState` phase or failure | — | `SessionStateFeature` → `SetupValidityFeature` | Validity flips to `.pending`/`.invalid(.sessionNotConnected)` until the connection stabilizes. |

## 8. Downstream Consumers

- **InitialSetupView** listens to `setupValidityStore.publisher.map(\.statuses)` and propagates readiness into `InitialSetupFeature`, unlocking navigation only after each capability is valid.
- **SetupTabsFeature** now scopes directly to `SetupValidityFeature`: it selects the first step whose status is not `.valid`, removing the legacy `SelectionStatus` heuristics.
- **SetupHealthCheckFeature** uses `SessionStateFeature` for live phases and can reference `CapabilityStore` / `SetupValidityFeature` for deeper diagnostics.

With this shared pipeline every setup surface reacts to the same chain of events: storage mutation → capability store / selection client → registry → session state → validity → UI.
