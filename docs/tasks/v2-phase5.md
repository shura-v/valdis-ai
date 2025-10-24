## Phase 5 — Feature migration (split into vertical slices)

> Execution order (strict only where noted):
> **5.1 Selection (Setup) → 5.2 ChatRoot → 5.3 ChatConversation → 5.4 ChatConversationList**.
> The goal is to keep each slice shippable and conflict-free with a **hard cutover** (no feature flags),
> avoiding broad UI refactors until its dependencies are stable; **no parallel runtimes** at any time.

### 5.1 Selection (Setup)
**Goal:** Complete provider/model onboarding before entering Chat. This is the app’s configuration/onboarding flow and must work standalone.

**Scope**
- Persist provider instances with **`authKind`** (`.none | .bearer`); set `.bearer` for Ollama, `.none` by default otherwise.
- Model selection for LLM (Ollama/Server‑backed), STT (WhisperKit on‑device), TTS (Apple, future “Audio mode”).
- Download/provision on‑device models with progress UI (WhisperKit); warn‑only health checks for Ollama/WhisperKit/Apple TTS.
- Store voice choice inside **`RoleSelection.paramsJSON`** (convention from Phase 4b/notes).

**Dependencies (DoR)**
- `ProviderInstance` supports `authKind`.
- v2 DI exposes capability factories; unsupported facets return `.unsupportedCombination` with warn‑logs (Phase 3).

**Definition of Done (DoD)**
- Selections resolve a concrete provider via v2 factories without touching legacy DTOs.
- Bearer/none auth applied deterministically when building connections.
- Download flow emits `ProvisionEvent` (`.starting → .progress* → .succeeded | .failed`).

**Tests** (see `docs/tests.md`)
- **LLMSelectionFeatureTests:** registry resolution, default model persistence, `.bearer/.none` handling, unsupported → disabled actions.
- **WhisperSelectionFeatureTests:** on‑device download with progress, “no network when onDevice”, health‑check gating.
- **TTSSelectionFeatureTests:** voice persisted inside `RoleSelection.paramsJSON`; warn‑only health checks.

---

### 5.2 ChatRoot
**Goal:** Wire the v2 runtime once, before any Chat screens: session registry + history attach/hydrate/flush.

**Scope**
- **Hard cutover:** remove legacy runtime wiring; only v2 wiring remains.
- Delete legacy clients/adapters from build targets for Chat scope.
- Bootstrapping **`SessionRegistry`** and **`HistoryProvider`**; lifecycle triggers:
  - iOS: `scenePhase == .active`, `NWPathMonitor.status == .satisfied`.
  - macOS: `NSWorkspace.didWakeNotification`, `NWPathMonitor.status == .satisfied`.
- **`HistorySyncStateClient`** JSON cursor read before attach, advance only on server‑confirmed events.
- Cancel discipline: `CancelID.history` isolated from `CancelID.llm`.

**Dependencies (DoR)**
- Phase 4b rules in place (cursor, dedup by `(updatedAt, id)`, transactional promotions).

**Definition of Done (DoD)**
- Reconnect pipeline order guaranteed: **`attach → hydrate → flush`**.
- No storage mutations before hydrate completes; reuse of `CancelID.history` deterministically cancels prior stream.
- Streams emit **one terminal `.error` then `finish()`** on fatal failure.

**Tests**
- Reducer attach & cancellation discipline; negative test for pre‑hydrate mutations.
- Single‑terminal‑error contract; stream replacement on `CancelID.history` reuse.

---

### 5.3 ChatConversation (detail screen)
**Goal:** Minimal “real” conversation on v2: optimistic temps → promotion, stable projections, server‑driven cursor advancement.

**Scope**
- Map `LlmSessionEvent` to reducer actions; separate `CancelID.llm` from history.
- On send: create `TempMessage` with client `id`; promote on server event in a **single transaction**, then delete temp.
- Message ordering by `(createdAt asc, id)`; projections only (no SwiftData fetches in Views).
- Cursor JSON advances **only** on server‑confirmed events.

**Dependencies (DoR)**
- ChatRoot wired (5.2) or temporarily stubbed attach/hydrate for local testing.

**Definition of Done (DoD)**
- Deduplication by `(updatedAt, id)`; mixed‑order batches advance using the **lexicographically greatest** pair.
- Byte‑for‑byte `id` preservation on promotion.
- Stable DTO ordering; no flicker/duplication during temp→durable promotion.

**Tests**
- Cursor advancement & idempotency (duplicates dropped, greatest‑pair used).
- Promotion identity checks and projection stability across reconnects.

---

### 5.4 ChatConversationList (list screen)
**Goal:** Stable conversation list with authority badges and idempotent title edits via server facet/queue.

**Scope**
- `@Query` merge (durable + temp) for **Conversations** with final sort by `(createdAt, id)`.
- Show **conversation authority** (server/client) and offline indicator.
- Title edit via `LlmConversationsFacet`; queue is FIFO, idempotent across reconnects.
- Navigate into 5.3 detail.

**Dependencies (DoR)**
- `TempConversation` promotion helpers shipped (Phase 4).

**Definition of Done (DoD)**
- Unsupported facet path provides user‑visible fallback and warn‑log.
- No reorder unless data changed (negative projection test).

**Tests**
- Queue idempotency on reconnect (`create/edit/delete`).
- Projection contract (data, not views) remains stable through reconnect.

---

### Cross‑slice guardrails (apply to 5.1–5.4)
- **Single writer:** all persistence via `WorkflowStorageClient`.
- **Streams:** one terminal `.error` → `finish()`; no double streams.
- **No parallel runtimes:** after each slice merges, delete legacy wiring and references; CI check fails on `Legacy*` imports/symbols.
- **Rollback = revert:** if needed, revert the slice merge commit; no runtime switches.
- **Warn‑level logs** for `.unsupportedCombination` and heartbeat misses (where applicable).

## Acceptance checklist

- [ ] WebSocket prototype streams `ServerBackedSessionEvent` via async sequences.
- [ ] LLM reducers observe the new event enum without referencing legacy DTOs.
- [ ] Storage promotions keep temp IDs identical to durable records.
- [ ] Servers never re-key client identifiers; commands and promotions remain
      idempotent by identifier.
- [ ] UI renders messages via `@Query` merge (no arrays cached in TCA stores).
- [ ] Legacy chat runtime removed from build targets; CI fails on `Legacy*` imports/symbols.
- [ ] Rollback strategy is **git revert** of the slice merge; no runtime switches.
- [ ] Automated tests cover registry ref-counting, CancelID reuse, facet
      idempotence, stream termination semantics, and the
      `.unsupportedCombination` failure path.
- [ ] Server-driven events echo the original client identifier and repeated
      deliveries remain safe.
- [ ] Reconnect pipeline triggers on iOS/macOS wake, active scene, and network
      satisfaction signals; order stays `attach → hydrate → flush`.
- [ ] WebSocket heartbeat treats two missed pongs as fatal: disconnect and
      immediately restart the reconnect pipeline.

