# Inference Pipeline Overview

This document captures the current shape of Valdis’s inference pipeline after the Stage D5 refactors (November 2025). It complements the forward-looking checklist in `../tasks/migration.md` and the design notes in `../tasks/inference-pipeline.md` by describing what already works today, how the moving parts interact, and which gaps remain before Stage D is complete.

> **Scope.** Covers both local (on-device) and server-backed inference flows, session/context management, realtime hooks, and recovery behaviour. Anything called out as “TODO” is still open on the migration checklist.

## Top-Level Components

- **CapabilitySessionsClient** – the authoritative façade over `CapabilitySessionRegistry`. It exposes `current`, `observe`, and `withLlmSession` and is now injected into every consumer that needs live LLM handles.
- **InferenceSessionsClient** – the Stage D3 façade layered on top of `CapabilitySessionsClient`. It provides session access helpers plus convenience APIs for `runInference`, cancellation, and before-disconnect hooks. Local + realtime paths still lean on it only partially (see TODOs below).
- **InferenceContextStore** – tracks active local inferences by `conversationId`. Connection identifiers are being phased out; disconnect hooks now cancel by conversation only because inference is treated as fire-and-forget.
- **LocalMessageFacet** – entry point for local inference submissions. It normalises messages, updates conversation state to `.streaming`, and delegates execution to `InferenceRunner`.
- **InferenceRunner** – orchestrates the local LLM pipeline. It leases the active session via `CapabilitySessionsClient.withLlmSession`, issues requests through `InferenceSessionsClient.runInference`, and retries whenever the active LLM session rolls over mid-flight.
- **ServerBackedMessageFacet** – queues, deduplicates, and submits messages to the server-backed providers. It now works on `ProviderSnapshot`/`SessionState`, keeps per-connection temp history, and relies on `ChatClient` for transport.
- **ChatClient** – unified client for server-backed inferences. After the Stage D5 rewrite it caches conversation context, uses `CapabilitySessionsClient.withLlmSession`, and translates coordinator/inference errors into `ChatClientError` so features can decide whether to retry, stay in `.sending`, or surface failures.
- **Realtime layer (`RealtimeRoutes`)** – only handles event routing and session validation. Disconnects do **not** auto-cancel inference anymore; pending work finishes in the background and late results are reconciled through history sync.

## Local Inference Flow (current state)

1. `ChatConversationFeature` builds a `LocalMessageRequest` with conversation metadata and optional cached `SessionState`; provider details now come exclusively from the leased session.
2. `LocalMessageFacet.submit` ingests the messages, records the active task in `InferenceContextStore`, flips the conversation to `.streaming`, and calls `startResponse`.
3. `startResponse` acquires a lease via `InferenceSessionsClient.withActiveSession`, validating the returned `SessionState` against the provider before launching inference.
4. The facet passes the leased `SessionState` into `InferenceRunner`.
5. `InferenceRunner` trims and validates the prompt, runs the request via `CapabilitySessionsClient.withLlmSession` ↔ `InferenceSessionsClient.runInference`, and receives a single `LlmResponseResult`. If the underlying session has already transitioned, it reacquires the latest `SessionState` and transparently retries.
6. The runner persists the terminal messages, updates conversation state, and clears `InferenceContextStore`. Cancellation paths clear the store even when the task is interrupted.

### Local Disconnect Handling

- Local inference no longer registers before-disconnect hooks. Requests continue
  running even if the realtime connection drops; reconnecting clients fetch the
  final response during history sync.
## Server-Backed Inference Flow (current state)

1. `ChatConversationFeature` asks `ServerBackedMessageFacet` to `submit`. The facet already keeps conversation context (provider snapshot, last known session, connection id) and temp history keyed by `(conversation, connection)`.
2. Before queueing a new request the facet checks for active responses and cancels duplicates without double-cancelling (Stage D5 queue rewrite).
3. The facet uses the new `ChatClient.setConversationContext` API to cache `ProviderSnapshot` + `SessionState` for the conversation. Missing context defaults `requiresConnection` to `true`, preventing offline submits.
4. `ChatClient.submit` leases the active session via `InferenceSessionsClient.withActiveSession`, validates provider/connection metadata, cancels previous active responses if needed, and calls `session.createResponse`.
5. Active responses are tracked per conversation. We no longer key them by connection id because provider switches and transient disconnects no longer tear down the active inference.
6. `ChatClient` normalises coordinator and inference session failures into `ChatClientError`. Transient session states (`sessionUnavailable`, `sessionNotConnected`) keep conversations in `.sending` so the feature can retry once the connection recovers; fatal errors still surface through `.error`.

### Server-Backed Disconnect & Recovery

- When a websocket connection drops we leave the active inference running. Pending user messages remain in temp storage and are flushed once the connection returns.
- `ChatConversationFeature` differentiates between transient errors (`sessionUnavailable` / `sessionNotConnected`) and fatal ones. Transient cases leave the conversation in `.sending` and rely on the toolbar reconnect indicator for user feedback.

## Error Handling Snapshot

- **Local pipeline** – Exceptions inside `InferenceRunner` propagate back to `LocalMessageFacet`, which logs the failure and flips the conversation to `.error` via `applyErrorState`. This matches legacy behaviour; once leases/barriers are in place we may replace it with a retry similar to the server-backed flow.
- **Server-backed pipeline** – `ChatClientError.sessionUnavailable` / `.sessionNotConnected` are treated as recoverable by both the facet and `ChatConversationFeature`. Other errors bubble up to `handleSubmissionFailure`, which transitions the conversation to `.error` and notifies observers.

## Outstanding Migration Work

The following checklist items are still open and will change the pipeline once implemented:

- **D3.R2** – ✅ Legacy `ProviderDescriptor` references removed; capability factories operate on `ProviderSnapshot`/`SessionState`.
- **D6** – ✅ Realtime routes now operate directly on `CapabilitySessionsClient` leases, threading provider/session metadata through websocket handlers and keeping `ChatConversationFeature` aligned with the new clients.
- **Testing (D7)** – Add integration coverage for cancel-on-disconnect, reconnect retries, and end-to-end realtime inference once the above migrations land.

## Usage Tips

- When calling into the server-backed facet or chat client, always supply the latest `SessionState` if available. The clients will sanity-check that the provider still matches before using it.
- For local inference, fetch a lease via `InferenceSessionsClient` and pass it into `LocalMessageRequest.session` so the facet can avoid additional `current` lookups and stick to the guarded `SessionState`.
- Disconnect hooks should only be used for bookkeeping (e.g. releasing keep-alive leases). Cancellation should be explicit: either the user sends a new message (local facet cancels the previous inference) or they hit an explicit “stop” action once we expose it.

## Updating This Document

- Keep this file in sync with the migration checklist. After each Stage D milestone lands, add a short section summarising behaviour changes and note any new TODOs.
- Once Stage D completes and the legacy registry is removed, fold the relevant parts into `docs/architecture.md` and demote this file to a historical note.
