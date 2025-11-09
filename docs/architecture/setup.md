# Setup & Selection Overview

This document captures the current state of the setup flow (November 2025) after the Stage C migration. It focuses on how provider selection interacts with the session stack, including the contract “change provider → reflect the new `SessionState`”. Historical notes live in `docs/tasks/done/v2-phase5.md` and `session-migration-plan.md`; the goal here is to document the stable behaviour we rely on today.

## Goals & Constraints

- Provide a single setup experience reused across onboarding, settings, and health check surfaces.
- Keep provider selection authoritative: once a user picks a provider, storage updates immediately and session bootstrap follows.
- Surface live session status (`SessionState.phase`, `failure`, connectivity requirements) inside setup without exposing transport details.
- Avoid legacy workflow dependencies—everything routes through v2 clients (`ModelProvisioningRouter`, `SetupSessionsClient`, `StorageSelectionClient`).

## Core Building Blocks

- **CapabilitySetupFeature** – per-capability reducer that lists provider instances, handles selection, hydrates provider-specific steps (Ollama, server-backed, Apple, Whisper), and observes `SessionState` for the chosen instance.
- **SetupSessionsClient** – thin façade over `CapabilitySessionsClient` plus setup-only operations (model listing, probes, voice enumerations). It delivers `AsyncStream<SessionState>` for setup UIs and exposes command helpers (`runProbeLLM`, `runDownloadModel`, etc.).
- **ModelProvisioningRouter** – orchestrates install/provision tasks and progress events used by the per-provider sub-features. Selection flows never talk directly to capability factories.
- **SelectionFeature / SelectionClient / StorageSelectionClient** – `StorageSelectionClient` remains the single writer for SwiftData selections; `SelectionClient` observes those records, resolves provider snapshots, and applies them to `CapabilitySessionsClient` (resetting chat + keep-alive when the LLM changes). `SelectionFeature` boots the client as part of the app shell so setup screens can assume selections are immediately reflected in session state.
- **SetupHealthCheckFeature** – read-only dashboard that observes `SessionState` for all capabilities and summarizes health (connected, connecting, failed) for quick diagnostics.
- **InitialSetupFeature** – top-level coordinator used during onboarding. It composes multiple `CapabilitySetupFeature` stores and gates navigation on their validity.

## Provider Selection Flow

1. **Hydration** – When a setup screen appears it sends `CapabilitySetupFeature.Action.task`, which now starts an observation on `SetupSessionsClient.observe(capability)`. Every `SessionState` update feeds back into the reducer, which derives the `ProviderHydration` payload (based on the provider embedded in the session), stores `currentProviderId`, clears pending selections, and then kicks off:
   - Loading provider snapshots from storage (`StorageProviderInstancesClient.list`) and sorting them for display.
   - Triggering provider-specific hydration (`.hydrate`), which instantiates the appropriate nested reducer (`OllamaSetupFeature`, `ServerBackedSetupFeature`, etc.) with session-derived configuration instead of SwiftUI-managed payloads.

2. **Selection** – Choosing a provider updates `pendingProviderId` and immediately writes the selection via `StorageSelectionClient.apply`. Because storage is the single writer, the background `SelectionClient` picks up the change, resets the LLM stack if needed, and reapplies the aggregated `CapabilitySessionSelection` so chat/history/state registries stay in sync.

3. **Provisioning** – The nested provider reducer drives any additional configuration (e.g. entering a base URL, downloading models). All long-running actions operate through `ModelProvisioningRouter` or `SetupSessionsClient` helpers, keeping IO outside SwiftUI.

4. **Session observation** – Each provider reducer subscribes to `SetupSessionsClient.observe(.capability)` and filters events to the selected instance. For example, `ServerBackedSetupFeature` listens for `SessionState` where `provider.id == instanceId` and maps `phase` into UI status:
   - `.connecting` / `.disconnecting` → “checking” spinner.
   - `.connected` → success state, validation passes.
   - `.failed` → error message sourced from `SessionState.failure?.displayMessage`.
   - `.idle` / `.noop` → neutral state (no active connection).

   Ollama and Whisper follow the same pattern, using session observation to invalidate stale credentials automatically.

5. **Completion** – Once the session reports `.connected` and the reducer confirms no pending changes, `isValid` flips to `true`. `InitialSetupFeature` aggregates those flags to let the user advance, while settings screens show the connected status inline.

## SessionState Presentation

- The setup UI never constructs status strings manually; it relies on mapped values from `SessionState` (phase, failure). `SetupHealthCheckFeature.deriveStatus` centralizes the conversion into human-readable labels (`Connected`, `Connecting`, `Failed: …`).
- When a provider loses connectivity (e.g. websocket drops), the observed `SessionState.phase` transitions away from `.connected`, instantly reflecting the degraded state in both the setup view and the health check dashboard. No explicit polling is required.
- Before-disconnect hooks can be registered through `SetupSessionsClient.addBeforeDisconnectHook` when a provider requires cleanup, but current setup flows rely on capability sessions to tear down automatically once selections change.

## Provider-Specific Notes

- **Server-backed LLM** – Normalizes host/port input (via `ServerBackedEndpoint`), saves configuration, and resets history artifacts when the endpoint changes. Displays live session phase so users know when the remote backend is reachable.
- **Ollama / Apple / Whisper** – Watch the same session stream; Ollama also handles bearer token storage, Apple & Whisper reflect the availability of local system resources.
- **History provider** – Selection is automatic based on the LLM choice (see Stage B docs). Setup UI doesn’t expose a separate picker, but `SetupHealthCheckFeature` still shows the history capability’s session state.

## Health Check Integration

- `SetupHealthCheckFeature` subscribes to `SetupSessionsClient.observe` for all capabilities (`.llm`, `.tts`, `.stt`) concurrently. Each stream feeds into `deriveStatus(from:)`, yielding a tuple of status + optional message.
- The health screen is intentionally read-only: it surfaces errors (e.g. session failure, missing provider secrets) and links back to the relevant setup page so the user can reconfigure.

## Outstanding Work / TODOs

- Stage E will revisit setup once inference leases land, ensuring provider changes don’t race with active leases.
- Realtime routes still rely on legacy descriptors during setup; once Stage D6 rewrites land we should document how provider changes propagate to realtime bootstrap.
- UI polish (status badges, explanatory copy) lives in product backlog; the architecture already exposes the necessary state.

## References

- `docs/tasks/done/v2-phase5.md` – Selection → Root → List → Conversation migration summary.
- `docs/tasks/done/session-migration-plan.md` – Session stack principles and setup integration checkpoints.
- `Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift`
- `Valdis/Core/Dependencies/SetupSessionsClient.swift`
- `Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift`
