# Provider/Role Update Requirements

_Work-in-progress doc capturing requirements for keeping CapabilitySessionRegistry and UI in sync with persistent selection/provider state._

## Triggers
- **Role selection change**: whenever `RoleSelection` switches to a new provider instance id, Registry must rebuild the corresponding session (by capability).
- **Current provider edit**: when the active `ProviderInstance` changes its connection-critical fields (baseURL, auth, secret, etc.), Registry must refresh the capability session even if the selection instance ID stayed the same.

## Goals (initial cut)
1. Make these triggers the only path to Registry updates (no manual refresh calls in views/reducers).
2. Ensure SwiftData replay on app launch drives Registry to the latest state before UI renders.
3. Surface the same state to UI via a CapabilityStore so setup screens/history/health use a single source of truth.

## Planned stores / observers
- ✅ `SessionStateFeature`: TCA store that subscribes to `CapabilitySessionRegistry` / `SessionStateRegistry`, exposing live `SessionState` per capability for every feature (setup, chat, health).
- ✅ `CapabilityStore`: list of current `RoleSelectionRecord` + active `ProviderSnapshot` per capability, backed by `RoleSelectionRepo.observe` and `ProviderInstanceRepo.observe` with `replayCurrent`.
- Registry itself will subscribe directly to the same SwiftData streams so it can re-run `ensureSession(for:)` without any UI-driven refresh calls.

_More sections (setup layer requirements, observers, etc.) TBD as we refine the design._
