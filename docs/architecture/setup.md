# Setup & Selection Overview

This document captures the current state of the setup flow (November 2025) after the Stage C/D migrations. It focuses on how provider selection interacts with the session stack and how readiness now flows through `SetupAggregator`. Historical notes live in `docs/tasks/done/v2-phase5.md` and `session-migration-plan.md`; the goal here is to document the stable behaviour we rely on today.

## Goals & Constraints

- Provide a single setup experience reused across onboarding, settings, and health check surfaces.
- Keep provider selection authoritative: once a user picks a provider, storage updates immediately and session bootstrap follows.
- Surface live session status (`SessionState.phase`, `failure`, inventory, language support) everywhere without exposing transport details.
- Avoid legacy workflow dependencies—everything routes through v2 clients (`CapabilitySessionsClient`, `ModelProvisioningRouter`, `SetupAggregatorClient`, `StorageSelectionClient`). `SetupSessionsClient`/`SetupValidityFeature` have been removed.

## Core Building Blocks

- **CapabilitySetupFeature** – per-capability reducer that lists provider instances, handles selection, hydrates provider-specific state via `CapabilitySetupFeature.ProviderHydration` (`.http(UUID)`, `.serverBacked`, `.apple`, `.whisper`, `.ttsKit`), embeds `HttpConnectionsFeature` / `HttpConnectionEditorFeature` for HTTP LLM connections, and observes `CapabilityStore.State.Entry` updates pushed in from the shared store.
- **SetupAggregator** – actor that fuses `CapabilitySessionsClient`, `CapabilityStore`, `CapabilityEvents`, `StorageInstallablesClient`, and the live `AppSettings` store into a single readiness snapshot. Each `CapabilityChannels` entry reports `session`, `resource`, and `params` statuses (`ok/missing/unavailable/languageMismatch`), so every consumer sees identical diagnostics.
- **SetupAggregatorClient** – dependency wrapper that starts/stops the aggregator and exposes `subscribe`/`current` helpers to reducers (`InitialSetupFeature`, `SetupTabsFeature`, `SetupHealthCheckFeature`, `ChatAudioFeature`) that need readiness snapshots.
- **ModelProvisioningRouter** – orchestrates install/provision tasks and progress events used by the per-provider sub-features. Selection flows never talk directly to capability factories.
- **SelectionFeature / StorageSelectionClient / CapabilitySessionsClient** – `StorageSelectionClient` remains the single writer for SwiftData selections, and `CapabilitySessionsClient` observes those writes to (re)connect capability sessions with the right provider snapshot. No aggregation layer sits between storage and the registry; `SetupAggregator` listens to the same feeds to derive readiness.
- **InitialSetupFeature / SetupTabsFeature** – subscribe to the `SetupAggregator` stream and gate navigation/badges off the reported channel statuses instead of keeping bespoke validity reducers.

## Provider Selection Flow

1. **Hydration** – When a setup screen appears it sends `CapabilitySetupFeature.Action.task`, which hydrates the reducer from the latest `CapabilityStore.State.Entry`. Provider snapshots come from `CapabilityStore`, so SwiftUI never fetches storage directly. `CapabilitySetupFeature.ProviderHydration` drives `.http(UUID)` (managed via `HttpConnectionsFeature` / `HttpConnectionEditorFeature`), `.serverBacked` (`ServerBackedSetupFeature`), `.apple` (`AppleProviderSetupFeature`), `.whisper` (`WhisperProviderSetupFeature`), and `.ttsKit` (`TtsKitProviderSetupFeature`) from that entry rather than view-managed state.
2. **Selection** – Choosing a provider updates `pendingProviderId` and immediately writes the selection via `StorageSelectionClient.apply`. `CapabilitySessionRegistry` observes that write per capability, resolves the new provider snapshot, and resets only the affected capability (LLM/STT/TTS) before reopening the session state streams.
3. **Provisioning** – The nested provider reducer drives any additional configuration (e.g. entering a base URL, downloading models). All long-running actions operate through `ModelProvisioningRouter` and storage clients, keeping IO outside SwiftUI.
4. **Readiness & validation** – Once the registry publishes the new session, `SetupAggregator` recomputes the channels for that capability: it validates provider/session alignment, checks inventory for the selected resource, validates Whisper installables, and enforces AppSettings language requirements for STT/TTS. `InitialSetupFeature` and `SetupTabsFeature` observe the resulting snapshot to mark steps complete and highlight blockers.

## SessionState & Readiness Presentation

- The setup UI no longer touches `SessionStateFeature` directly for readiness. Instead, `SetupAggregator` watches `capabilitySessions.observe(.capability)` itself and feeds the latest session plus store entry into `makeChannels`. This keeps the readiness derivation in one place and ensures every consumer sees the same error strings.
- When a provider loses connectivity (e.g. websocket drops), the observed `SessionState.phase` transitions away from `.connected`, `SetupAggregator` recomputes the capability channels, and tabs/health overlays reflect the degraded state instantly. No explicit polling is required.
- STT/TTS language mismatches are enforced in the aggregator: it listens to the live `AppSettings` store, normalizes the selected language, and emits `.languageMismatch` statuses the moment the user switches to an unsupported locale or picks a TTS voice that does not match the global language.

## Provider-Specific Notes

- **Server-backed LLM** – Normalizes host/port input (via `ServerBackedEndpoint`), saves configuration, and relies on `SetupAggregator` to surface transport errors and loopback warnings.
- **`.http` / Apple / Whisper / TtsKit** – `.http` connections are managed via `HttpConnectionsFeature` and `HttpConnectionEditorFeature`; Apple, Whisper, and TtsKit hydrate credentials and installables via their reducers. Readiness toggles only through the aggregator: missing models, installables, or session mismatches surface via its channel statuses.
- **History provider** – Selection is automatic based on the LLM choice (see Stage B docs). Setup UI doesn’t expose a separate picker, but `SetupAggregator` still computes health for history so diagnostics stay aligned.

## Health & Downstream Consumers

- `SetupHealthCheckFeature` subscribes to the shared `SetupAggregator` snapshot stream. It no longer opens its own capability session observers; all diagnostics come from the aggregator’s `CapabilityChannels`.
- `InitialSetupFeature` updates its step validity from the snapshot inside `updateStepValidity(state:snapshot:)`, so onboarding gates match the setup tabs and audio guards.
- `SetupTabsFeature` watches the same snapshots to derive badge counts, preferred-step navigation, and “Open Setup” deep links from `SetupAggregator.ChannelStatus`.
- `ChatAudioFeature` monitors the STT channel (`setupSnapshotUpdated`) so audio recording stays disabled until Whisper is configured and connected; the same snapshot drives “configure in setup” banners throughout chat.

## Outstanding Work / TODOs

- Stage E will revisit setup once inference leases land, ensuring provider changes don’t race with active leases.
- Realtime routes still rely on legacy descriptors during setup; once Stage D6 rewrites land we should document how provider changes propagate to realtime bootstrap.
- UI polish (status badges, explanatory copy) lives in product backlog; the architecture already exposes the necessary state.

## References

- `docs/tasks/done/v2-phase5.md` – Selection → Root → List → Conversation migration summary.
- `docs/tasks/done/session-migration-plan.md` – Session stack principles and setup integration checkpoints.
- `Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift`
- `Valdis/Features/Setup/Health/SetupAggregator.swift`
- `Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift`
