# Remove ConversationState.sending and make streaming server-authored

## Context
- After wiring server-backed inference to rely exclusively on `conversation.updated`, we still maintain a bespoke `.sending` state in `ConversationState`. This value is only used locally (ChatConversationFeature keeps a `historyPhase` + flush backlog in SwiftData temp history) yet it lives in SwiftData and leaks into other clients via realtime.
- The new flow already proved we don't need server-side `.sending`: the coordinator emits `streaming` / `idle` / `error`, while the reducer keeps track of its own buffered flushes via `historyPhase` and `isFlushInFlight`. Keeping `.sending` in the model causes noisy state flips (`streaming → sending → idle`) and encourages old codepaths to look at storage instead of reducer flags.

## Goals
1. Remove `.sending` from `ConversationState` (model + serialization + predicates) and update all call sites to rely on feature-owned flags (`ChatConversationFeature.State.historyPhase`, `isFlushInFlight`, SwiftData temp history).
2. Introduce a single `State.isSending` bool in `ChatConversationFeature`; set it to `true` as soon as we enqueue a user message, and flip it back to `false` **only** when the corresponding `conversation.item.added` arrives. Do not mix in other signals (`historyPhase`, flush status, retries, etc.) or add backup heuristics “just in case”.
3. Server-backed flows continue to treat `conversation.updated` (from realtime) as the sole source for `streaming`/`idle`/`error`. No local writes besides temp history management.
4. Update realtime payloads/tests/docs to reflect the reduced enum surface and make sure exporters/importers remain backwards-compatible (e.g. map old `.sending` to `.idle` on decode).

## Acceptance Criteria
- `ConversationState` enum only has `.idle`, `.streaming`, `.error`, and serialization handles the missing case gracefully (old payloads parse but map `.sending`→`.idle`).
- Chat reducers/tests use their own flags for “is sending”; no UI relies on the SwiftData state to show the spinner.
- Local + server-backed facet tests stay green (re-run `ServerBackedMessageFacetTests`, `LocalMessageFacetTests`, `ChatConversationFeatureTests`).
- Documentation (`docs/architecture/inference.md`, `docs/architecture/sessions.md`) reflects that “sending” is now UI-only, while streamed states are server-authored.
