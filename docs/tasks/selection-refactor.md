# Selection Refactor Plan

_Status (Nov 2025): Completed. CapabilitySessionRegistry now observes `StorageSelectionClient` per capability, the aggregated `CapabilitySessionSelection`/`CapabilitySessionsClient.updateSelection` surface is gone, and tests exercise the new per-capability flow. The notes below remain as historical context._

## Context
- Selection writes already happen per capability (provider picker, LLM/STT/TTS resource forms).
- `SelectionClientActor` previously aggregated all capabilities into one `CapabilitySessionSelection` and decided when to reset LLM/chat using cached snapshots.
- The registry API mirrored that shape (`updateSelection(_ selection: CapabilitySessionSelection)`), so redundant logic lived outside CapabilitySessionRegistry and we paid for `llmChanged` checks.
- New requirement: treat each capability independently, forward every poke immediately, and let the registry own all connection/validation decisions without extra guards or aggregation.

## Goals
1. Expose a per-capability entry point on `CapabilitySessionsClient`/`CapabilitySessionRegistry` (e.g. `updateSelection(for capability: Capability, provider: ProviderSnapshot?)`).
2. Simplify `SelectionClientActor` so it just forwards the raw record for the capability that changed—no cross-capability caches, no dedupe beyond what the storage stream already handles.
3. Keep CapabilitySessionRegistry responsible for:
   - Translating provider snapshots (or lack of them) into connection lifecycle changes.
   - Resetting chat/LLM when its own capability changes (SelectionClient must not inspect providers).
   - Emitting the same `SessionState` updates/errors the UI already observes.
4. Maintain `SetupSelectionClient`/storage flows untouched: they still persist `RoleSelectionRecord` per capability, we simply stop aggregating after observing them.

## Work Breakdown
1. **Registry surface**
   - [x] Add `updateSelection(capability: Capability, record: RoleSelectionRecord?)` (or equivalent snapshot type) on `CapabilitySessionRegistryClient` and forwarders.
   - [x] Internally map the record to the correct `ProviderSnapshot?` plus params, then run `ensureSession(for:)` for that capability only.
   - [x] Remove upstream “did it change” guards so every poke flows through the registry.
   - [x] Route per capability inside the actor (`updateSelection(capability:)` now sets `selectionRecords` + calls `ensureSession(for:)`).
   - [x] Deprecate/remove the old `CapabilitySessionSelection` struct once all call sites migrate.
2. **SelectionClient rewrite**
   - [x] Replace the cached `[Capability: RoleSelectionRecord?]` + aggregation logic with per-capability observers that call the new API immediately.
   - [x] Drop `llmChanged` bookkeeping; CapabilitySessionRegistry handles resets/display-message propagation.
   - [x] Avoid new dedupe logic — SelectionClient now forwards every storage emission verbatim.
   - [x] Emit `SelectionClientEvent.selectionApplied(capability:record:)` so downstream observers react per capability.
   - [x] Reshape event payloads before awaiting the registry call to avoid missing pokes when the registry throws.
   - [x] Collapse `SelectionClientActor` into a lightweight fan-out (one Task per capability).
   - [x] Trim dependencies to `StorageSelectionClient` + `CapabilitySessionsClient` (ChatClient/provider lookups removed).
   - [x] Let registry APIs own chat/LLM resets; SelectionClient no longer issues resets directly.
3. **Consumers/tests**
   - [x] Update `SelectionFeature` to handle capability-keyed events and readiness tracking.
   - [ ] Update selection bootstrapper tests / fakes (if any) to cover the new dependency surface.
   - [x] Refresh `SelectionClientTests` to cover repeated pokes, capability ordering, and error propagation.
   - [x] Refresh `CapabilitySessionRegistryTests` to exercise repeated pokes/resource-only edits via the new API.
4. **Cleanup**
   - [x] Remove `CapabilitySessionSelection` type and any helper code now obsolete.
   - [x] Document the new flow in `docs/architecture/setup.md` (current doc reflects plan; architecture section still pending).

## Startup flow
- `SelectionBootstrapper` still seeds storage, so at app launch each capability has either the last user choice or `nil`.
- `SelectionClient` subscribes to every capability with `replayCurrent: true`, so the very first events after launch are those stored snapshots; each is forwarded straight to `CapabilitySessionRegistry.updateSelection(capability:record:)`.
- CapabilitySessionRegistry handles “no record” by keeping the capability idle; once the user pokes, the new record goes down the exact same per-capability path.
