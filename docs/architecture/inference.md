# Inference Pipeline Overview

This document captures the current shape of Valdis’s inference pipeline after the Stage D5 refactors (November 2025). It complements the forward-looking checklist in `../tasks/migration.md` and the design notes in `../tasks/inference-pipeline.md` by describing what already works today, how the moving parts interact, and which gaps remain before Stage D is complete.

> **Scope.** Covers both local (on-device) and server-backed inference flows, session/context management, realtime lifecycle, and recovery behaviour. See `../glossary.md` for the “server-backed” (aka host runtime) terminology. Anything called out as “TODO” is still open on the migration checklist.

[Inference diagram: realtime and local chat](inference-paths.html). Both enter `LocalMessageFacet` and use the same `InferenceRunner` path to the HTTP provider. Only the realtime client crosses a WebSocket.

## Server-Backed Topology (primary scenario)

- **Client/host split.** Server-backed mode exists for iPhone. The phone cannot run inference locally, so it connects (usually via Tailscale) to the user’s Mac.
- **Mac-hosted realtime server.** The Mac runs `RealtimeServerRunner`, which exposes websocket routes to remote clients. Every inbound chat command, including history sync, travels through those routes.
- **Local execution only.** Even in server-backed mode the Mac executes inference exclusively via `LocalMessageFacet` → `InferenceRunner`. `RealtimeRoutes` immediately forward `conversation.items.create` / `conversation.response.*` events into the local facet; no server-side “remote provider” exists.
- **History on the same channel.** `HistoryPipeline` traffic (sync requests/responses) also rides on the realtime websocket. Remote clients never touch the Mac’s SwiftData store directly; the host remains the only writer for its storage, and there is no iCloud/CloudKit replication of chat data. Remote devices keep their own caches/cursors locally.
- **Shared durable state.** Local chat on the Mac writes into that same SwiftData store (single writer per device). When the realtime server is running, every local mutation (`conversation.items.*`, `conversation.response.*`, history sync) is mirrored back to connected clients over websocket so their caches stay aligned even though the writes originated on the host.
- **Loopback guard.** When the realtime server is running, loopback validation keeps the UI from selecting a server-backed provider on the same Mac. That guarantees there is exactly one server-backed session (serving remote clients) while local UI continues to talk to the local facet directly.

Everything else in this file builds on that topology: “server-backed” refers to remote clients traversing the websocket bridge, not an alternate inference stack.

## Top-Level Components

- **CapabilitySessionsClient** – the authoritative façade over `CapabilitySessionRegistry`. It exposes `current`, `observe`, and `withLlmSession` and is now injected into every consumer that needs live LLM handles.
- **InferenceSessionsClient** – the Stage D3 façade layered on top of `CapabilitySessionsClient`. It provides session access helpers plus convenience APIs for `runInference` and cancellation. Local + realtime paths still lean on it only partially (see TODOs below).
- **ConversationRuntimeStore** – tracks active local inferences by `conversationId`. Connection identifiers are gone; session lifecycle decisions hinge on explicit provider/phase transitions.
- **LocalMessageFacet** – entry point for local inference submissions. It normalises messages, updates conversation state to `.streaming`, and delegates execution to `InferenceRunner`.
- **InferenceRunner** – orchestrates the local LLM pipeline. It leases the active session via `CapabilitySessionsClient.withLlmSession`, issues requests through `InferenceSessionsClient.runInference`, and retries whenever the active LLM session rolls over mid-flight.
- **ServerBackedMessageFacet** – queues, deduplicates, and submits messages to the server-backed providers. It now works on `ProviderSnapshot`/`SessionState`, keeps per-connection temp history, and calls `InferenceSessionsClient.runInference`/`resumeInference` directly, handling retries and cancellation itself.
- **PromptOrchestrator** – composes every `PromptEnvelope` (global prompt + mode prompt + optional user custom instructions + trimmed history) before capability clients ever see the request. `InferenceRunner` calls it exactly once per inference, logs the resolved system prompts/history counts, and writes the resulting envelope onto `LlmInferenceRequest`. Provider adapters (`OllamaPromptBuilder`, future clients) then perform a mechanical mapping from envelope chunks to the provider’s wire format and must never inject or recompute prompts on their own.
- **Realtime layer (`RealtimeRoutes`, chat facets, transports)** – runs on the Mac host. It terminates websocket commands from remote devices, forwards conversation/history requests straight into `LocalMessageFacet`/`HistoryPipeline`, and mirrors session state back down the pipe. Cleanup happens when `.llm` transitions through `.disconnecting`, so there is no separate hook registry or cancellation fan-out anymore.

## Local Inference Flow (current state)

1. `ChatConversationFeature` builds a `LocalMessageRequest` with conversation metadata and optional cached `SessionState`; provider details now come exclusively from the leased session.
2. `LocalMessageFacet.submit` ingests the messages, records the active task in `ConversationRuntimeStore`, flips the conversation to `.streaming`, and calls `startResponse`. If a new user message arrives while an inference is still running, ingest cancels the previous run (via `InferenceSessionsClient.cancelInference`) so the latest user intent wins; there are no other implicit cancellation triggers (disconnects just surface an error).
3. `startResponse` acquires a lease via `InferenceSessionsClient.withActiveSession`, validating the returned `SessionState` against the provider before launching inference.
4. The facet passes the leased `SessionState` into `InferenceRunner`.
5. `InferenceRunner` trims and validates the prompt, runs the request via `CapabilitySessionsClient.withLlmSession` ↔ `InferenceSessionsClient.runInference`, and receives a single `LlmResponseResult`. If the underlying session has already transitioned, it reacquires the latest `SessionState` and transparently retries.
6. The runner persists the terminal messages, updates conversation state, and clears `ConversationRuntimeStore`. Cancellation paths clear the store even when the task is interrupted.
7. Automatic restarts happen in the chat reducer (`resumeResponseAfterHistoryIfNeeded`) once history syncing finishes and the active provider is ready; history itself no longer replays user items.

### Local Disconnect Handling

Local inference ignores realtime disconnects. Requests continue running even if
the websocket drops; reconnecting clients fetch the final response during the
next history sync. Provider switches triggered by selection changes surface
through `SessionState.phase = .disconnecting`, and the runner retries with the
new lease before surfacing an error.

### PromptEnvelope Contract

- `PromptOrchestrator` is the only place that assembles system prompts and prunes history. It resolves the preferred language, templates (`GLOBAL_PROMPT`, mode title/text/voice prompts), optional user instructions from `LLMParams`, and applies tokenizer-driven `num_keep` padding.
- Every inference path (local UI, remote/server-backed submissions, capability resumptions) calls the orchestrator via `InferenceRunner` before hitting a capability adapter. The resulting `PromptEnvelope` is stored on `LlmInferenceRequest` so the request/response pipeline, diagnostics, and provider adapters all observe the same prompt snapshot.
- Capability adapters (Ollama today, future providers later) remain “dumb”: they receive an envelope, log the supplied system chunks, map `PromptChunk`s into the provider’s payload structure, and pass `envelope.numKeepTokens` through untouched. They must not rebuild prompts, look up templates, or infer language/mode on their own—even in server-backed scenarios where the remote client submitted the original message over websocket.
- Because `PromptEnvelope` exists before transport selection, server-backed facets never duplicate prompt assembly. Incoming realtime messages still route through `LocalMessageFacet` → `InferenceRunner`, and that shared runner ensures that local vs server-backed inference produce identical envelopes and logs for parity/debuggability.
## Server-Backed Inference Flow (current state)

1. `ChatConversationFeature` asks `ServerBackedMessageFacet` to `submit`. The facet already keeps conversation context (provider snapshot, last known session, connection id) and temp history keyed by `(conversation, connection)`.
2. Before queueing a new request the facet checks for active responses and cancels the previous stream only in that scenario (the latest user message always wins).
3. The facet resolves the active session via `InferenceSessionsClient.current(.llm)`, validates that the leased provider matches the selected snapshot, and builds an `LlmInferenceRequest`/`LlmResponseResumeRequest` on the spot (no intermediate envelope).
4. Requests run through `InferenceSessionsClient.runInference` / `resumeInference`. Observation tasks live inside the facet (`observersByResponse`) so we can clean them up whenever the provider changes or the lease drops.
5. Active responses remain tracked per conversation so that a brand-new user message cancels the previous stream via `InferenceSessionsClient.cancelInference`. That is still the only implicit cancel path; disconnects merely clear bookkeeping.
6. Errors come back as `InferenceSessionsError`. Transient cases (`sessionUnavailable`, `sessionNotConnected`) keep the reducer’s flush flags (`historyPhase`, `isFlushInFlight`) active and leave SwiftData temp history pending so the feature can retry once the connection recovers; fatal errors surface through `handleSubmissionFailure` and flip the conversation to `.error`.
7. Conversation state is now treated as server-authoritative: the facet no longer mutates `Conversation.state` directly and instead watches `conversation.updated` events to reflect streaming/error/idle transitions in storage.

### Server-Backed Disconnect & Recovery

- When a websocket connection drops mid-flight we simply surface the transport error back to the UI. Session transitions to `.disconnecting` clear per-connection tracking but do not issue cancellation calls; only the next user submission can supersede the previous stream.
- `ChatConversationFeature` differentiates between transient errors (`sessionUnavailable` / `sessionNotConnected`) and fatal ones. Transient cases keep pending SwiftData temps + `isFlushInFlight` active and rely on the toolbar reconnect indicator for user feedback; fatal ones clear the backlog and surface `.error`.

### Ordering & Pending Flush Guard Rails

- Temp messages are created immediately upon user input. The UI never waits for network round-trips to render them; durable history sync is the only prerequisite for flushing pending SwiftData temps.
- Once `historyPhase` flips back to `.idle`, the reducer must flush regardless of the current `ConversationSnapshot.state`. Storage may still say `.streaming`, but pending/“sending” semantics now live entirely in reducer state.
- The only valid reasons to defer flushing are:
  1. History is still syncing (we need the durable snapshot before auto-restarting inference).
  2. The selected provider requires an active transport and `InferenceSessionsClient` reports it as unavailable (`InferenceSessionsError.sessionUnavailable` / `.sessionNotConnected`).
- Server-backed providers already deduplicate by `message_id`. Never add extra “safety” logic that prevents a user send: correctness lives in the upstream contract, UX wins even if the local server does extra work.
- Conversation state transitions are now strictly server-authored (`.idle`/`.streaming`/`.error`). Reducers derive any “sending” indicator from `historyPhase`, `isFlushInFlight`, and `isSending`. Limiting flushes “just in case” is forbidden per `AGENTS.md`.

## Error Handling Snapshot

- **Local pipeline** – Exceptions inside `InferenceRunner` propagate back to `LocalMessageFacet`, which logs the failure and flips the conversation to `.error` via `applyErrorState`. This matches legacy behaviour; once leases/barriers are in place we may replace it with a retry similar to the server-backed flow.
- **Server-backed pipeline** – `InferenceSessionsError.sessionUnavailable` / `.sessionNotConnected` are treated as recoverable by both the facet and `ChatConversationFeature`. Other errors bubble up to `handleSubmissionFailure`, which transitions the conversation to `.error` and notifies observers.

## Outstanding Migration Work

The following checklist items are still open and will change the pipeline once implemented:

- **D3.R2** – ✅ Legacy `ProviderDescriptor` references removed; capability factories operate on `ProviderSnapshot`/`SessionState`.
- **D6** – ✅ Realtime routes now operate directly on `CapabilitySessionsClient` leases, threading provider/session metadata through websocket handlers and keeping `ChatConversationFeature` aligned with the new clients.
- **Testing (D7)** – Add integration coverage for user-driven cancellation (new message superseding an in-flight one), reconnect retries, and end-to-end realtime inference once the above migrations land.

## Usage Tips

- When calling into the server-backed facet or chat client, always supply the latest `SessionState` if available. The clients will sanity-check that the provider still matches before using it.
- For local inference, fetch a lease via `InferenceSessionsClient` and pass it into `LocalMessageRequest.session` so the facet can avoid additional `current` lookups and stick to the guarded `SessionState`.
- Cleanup now hinges on the streamed `SessionState`: watch for `.disconnecting` to reset pipeline bookkeeping (history, server-backed submissions). Websocket drops simply surface an error; cancellation happens only when a new user message arrives for that conversation.

## Updating This Document

- Keep this file in sync with the migration checklist. After each Stage D milestone lands, add a short section summarising behaviour changes and note any new TODOs.
- Once Stage D completes and the legacy registry is removed, fold the relevant parts into `docs/architecture.md` and demote this file to a historical note.
