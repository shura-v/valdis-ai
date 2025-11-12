# Reconnect simplification

## Goal
Drive all capability reconnects purely from provider snapshot/selection changes. Remove manual `updateSessionForCapability` calls so “Poke” and setup flows rely entirely on storage updates, eliminating redundant websocket restarts.

## Checklist
- [x] Audit setup reducers (Ollama, ServerBacked, etc.) and remove direct `updateSessionForCapability` calls; rely on storage writes + `refreshInventory` only.
- [x] Confirm `CapabilitySessionRegistry` reacts to storage snapshot edits by reconnecting automatically; add tests if coverage is missing.
- [x] Hide or deprecate `CapabilitySessionsClient.updateSessionForCapability` from the public surface (keep internal if tests need it), documenting the new contract.
- [x] Document and enforce the new refresh behavior: “Poke” never calls `refreshInventory`; only the explicit “Update models/voices” buttons do. When a refresh is requested, run it immediately if the session is `.connected`, trigger a reconnect (and handshake) if the phase is `.disconnected`/`.failed`, and do nothing while `.connecting` so we don’t stack duplicate requests.
- [x] Verify logging/telemetry reflects the single source of truth (provider snapshot) and that repeated “Poke” on an unchanged, connected provider produces zero websocket restarts.
