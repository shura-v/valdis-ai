# LastResource-backed selection hydration

## Context
- Setup flows currently treat every provider pick as a fresh poke: they apply `StorageSelectionWrite` with an empty `resourceID`, which wipes per-provider configuration.
- The storage layer still persists the last resource per provider instance via `LastResourceRepo`, but nothing reads that table, so users lose their prior Whisper model / TTS voice whenever they reselect the same provider.

## Goal
Reuse the persisted `LastResource` snapshot to pre-populate setup reducers (Whisper, Apple TTS, future providers) whenever a provider instance becomes active, without reintroducing the legacy repos into feature code.

## Requirements
1. Expose a read client for `LastResource` (or extend `StorageClient`) so reducers can fetch the last-known resource for a given instance without touching SwiftData directly.
2. When `CapabilitySetupFeature` hydrates a provider mode, pass the remembered resource/params into the child reducer so it can seed `selectedModel` / voice selection before falling back to defaults.
3. Keep `RoleSelection` as the source of truth: LastResource only populates initial state. If the stored resource is missing or invalid (not in inventory), fall back to defaults and update LastResource on the next successful apply.
4. Cover at least Whisper + Apple TTS reducers with tests proving that reselecting a provider reuses the remembered resource when it still exists and gracefully ignores it otherwise.

## Out of scope
- Changing the current poke/reconnect contract (still wipe RoleSelection to trigger the registry).
- Introducing caches or skipping storage writes; LastResource is only a hint.

## Acceptance
- Re-selecting a previously configured Whisper provider immediately shows the prior model without user input.
- Same for Apple TTS voices.
- Unit tests exercise both the remembered-path and fallback path for each capability.
