# Selection Refactor Plan

## Context
- Selection writes already happen per capability (provider picker, LLM/STT/TTS resource forms).
- `SelectionClientActor` currently aggregates all capabilities into one `CapabilitySessionSelection` and decides when to reset LLM/chat using cached snapshots.
- The registry API mirrors that shape (`updateSelection(_ selection: CapabilitySessionSelection)`), so we keep redundant logic outside CapabilitySessionRegistry and pay for `llmChanged` checks.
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
   - Add `updateSelection(capability: Capability, record: RoleSelectionRecord?)` (or equivalent snapshot type) on `CapabilitySessionRegistryClient` and forwarders.
   - Internally map the record to the correct `ProviderSnapshot?` plus params, then run `ensureSession(for:)`.
   - No upstream “did it change” guards — every call (provider change, resource switch, parameter tweak) runs through the registry, which alone decides whether to reconnect, reuse, or error.
   - Route per capability inside the actor (e.g., `handleLlmSelection(record:)`, `handleSttSelection(record:)`, `handleTtsSelection(record:)`) so existing `CapabilitySessionRegistry+LLM/STT/TTS.swift` extensions stay the single owners of their lifecycle logic.
   - Deprecate/remove the old `CapabilitySessionSelection` struct once all call sites migrate.
2. **SelectionClient rewrite**
   - Replace the cached `[Capability: RoleSelectionRecord?]` + aggregation logic with per-capability observers that call the new API immediately.
   - Drop `llmChanged` bookkeeping; CapabilitySessionRegistry will handle resets/display-message propagation.
   - Do not add any new dedupe logic (even comparing `updatedAt`): SelectionClient simply forwards what storage emitted, whether the change is provider, params, or just a repeated poke.
   - Keep stream emissions for `SelectionFeature` (`SelectionClientEvent.selectionApplied`) but emit events keyed by capability + record so downstream observers can still know something changed.
3. **Consumers/tests**
   - Update `SelectionFeature`, selection bootstrapper tests, and any client fakes to match the new API.
   - Refresh `CapabilitySessionRegistryTests`/`SelectionClientTests` to cover repeated pokes (same provider, new `updatedAt`), resource/param-only edits, and ensure the registry receives per-capability calls in order without interception.
4. **Cleanup**
   - Remove `CapabilitySessionSelection` type and any helper code now obsolete.
   - Document the new flow here + in `docs/architecture/setup.md`, emphasizing “poke writes → SelectionClient forwards capability-only update → registry connects or reports failure” (including launch-time replays) and that no extra validation lives outside `CapabilitySessionRegistry`.

## Startup flow
- `SelectionBootstrapper` still seeds storage, so at app launch each capability has either the last user choice or `nil`.
- `SelectionClient` subscribes to every capability with `replayCurrent: true`, so the very first events after launch are those stored snapshots; each is forwarded straight to `CapabilitySessionRegistry.updateSelection(capability:record:)`.
- CapabilitySessionRegistry handles “no record” by keeping the capability idle; once the user pokes, the new record goes down the exact same per-capability path.
