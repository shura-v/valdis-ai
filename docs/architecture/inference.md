# Inference Pipeline Overview

This document captures the current shape of Valdis’s inference pipeline after the Stage D5 refactors (November 2025). It complements the forward-looking checklist in `../tasks/migration.md` and the design notes in `../tasks/inference-pipeline.md` by describing what already works today, how the moving parts interact, and which gaps remain before Stage D is complete.

> **Scope.** Covers both local (on-device) and server-backed inference flows, session/context management, realtime hooks, and recovery behaviour. Anything called out as “TODO” is still open on the migration checklist.

## Top-Level Components

- **CapabilitySessionsClient** – the authoritative façade over `CapabilitySessionRegistry`. It exposes `current`, `observe`, and `withLlmSession` and is now injected into every consumer that needs live LLM handles.
- **InferenceSessionsClient** – the Stage D3 façade layered on top of `CapabilitySessionsClient`. It provides session access helpers plus convenience APIs for `runInference`, cancellation, events, and before-disconnect hooks. Local + realtime paths still lean on it only partially (see TODOs below).
- **InferenceContextStore** – tracks active local inferences by `conversationId` and `connectionId`. After the recent work it stores connection metadata so disconnect hooks can cancel outstanding jobs safely.
- **LocalMessageFacet** – entry point for local inference submissions. It normalises messages, updates conversation state to `.streaming`, and delegates execution to `InferenceRunner`.
- **InferenceRunner** – orchestrates the local LLM pipeline. It still acquires sessions through the legacy `LegacySessionRegistry` (Stage D4 migration pending), but now passes through provider/session metadata so higher layers keep a consistent view.
- **ServerBackedMessageFacet** – queues, deduplicates, and submits messages to the server-backed providers. It now works on `ProviderSnapshot`/`SessionState`, keeps per-connection temp history, and relies on `ChatClient` for transport.
- **ChatClient** – unified client for server-backed inferences. After the Stage D5 rewrite it caches conversation context, uses `CapabilitySessionsClient.withLlmSession`, and translates coordinator/inference errors into `ChatClientError` so features can decide whether to retry, stay in `.sending`, or surface failures.
- **Realtime layer (`RealtimeRoutes`, `LocalMessageFacet.cancelActiveForConnection`, etc.)** – wires websocket disconnects into before-disconnect hooks and facet cancellations. Routing still uses a mix of new/legacy helpers, but cancel-on-disconnect now propagates correctly for both local and server-backed flows.

## Local Inference Flow (current state)

1. `ChatConversationFeature` builds a `LocalMessageRequest` with provider/session hints from selection state.
2. `LocalMessageFacet.submit` ingests the messages, stores the originating `connectionId` in `InferenceContextStore`, flips the conversation to `.streaming`, and calls `startResponse`.
3. `startResponse` resolves a `SessionState` in two steps:
   - Prefer the explicit `request.session` (when the caller already looked up the active session).
   - Fall back to `InferenceSessionsClient.current(.llm)` (still a plain `current` call; TODO: migrate to leases).
4. The facet passes both `ProviderSnapshot` and `SessionState?` into `InferenceRunner`.
5. `InferenceRunner` trims and validates the prompt, then acquires an LLM session through `LegacySessionRegistry.acquire` using a `ProviderDescriptor` derived from the snapshot. It cancels any previous local inference for the conversation, attaches the event stream task, and issues `session.createResponse`.
6. Events from the session update messages/history through `InferenceRunner.consumeEvents`, and terminal events trigger cleanup in `InferenceContextStore`.

### Local Disconnect Handling

- `InferenceContextStore` now records `connectionId` metadata. When realtime signals `beforeDisconnect`, `LocalMessageFacet.cancelActiveForConnection` checks the stored metadata and only resets conversations that still belong to the disconnecting connection, avoiding races with reconnects.
- Remaining work: `LocalMessageFacet` still accesses `InferenceSessionsClient.current` directly, and `InferenceRunner` still owns the legacy session acquisition. TODOs D4.R1–D4.R5 track migrating these pieces onto `withActiveSession` leases and capability-level barriers.

## Server-Backed Inference Flow (current state)

1. `ChatConversationFeature` asks `ServerBackedMessageFacet` to `submit`. The facet already keeps conversation context (provider snapshot, last known session, connection id) and temp history keyed by `(conversation, connection)`.
2. Before queueing a new request the facet checks for active responses and cancels duplicates without double-cancelling (Stage D5 queue rewrite).
3. The facet uses the new `ChatClient.setConversationContext` API to cache `ProviderSnapshot` + `SessionState` for the conversation. Missing context defaults `requiresConnection` to `true`, preventing offline submits.
4. `ChatClient.submit` wraps `CapabilitySessionsClient.withLlmSession` to grab a live session. It validates request envelopes, cancels previous active responses if needed, and calls `session.createResponse`.
5. Active responses are tracked per conversation and per connection so reconnect/disconnect hooks (`cancelAllForConnection`) can cooperate with realtime.
6. `ChatClient` now normalises coordinator and inference session failures into `ChatClientError`. Transient session states (`sessionUnavailable`, `sessionNotConnected`) keep conversations in `.sending` so the feature can retry once the connection recovers; fatal errors still surface through `.error`.

### Server-Backed Disconnect & Recovery

- When a websocket connection drops, realtime invokes `cancelAllForConnection`. The chat client marks responses as cancelling, listens for terminal events, and clears state even if the event stream ends abruptly.
- `ChatConversationFeature` differentiates between transient errors (`sessionUnavailable` / `sessionNotConnected`) and fatal ones. Transient cases leave the conversation in `.sending` and rely on the toolbar reconnect indicator for user feedback.

## Error Handling Snapshot

- **Local pipeline** – Exceptions inside `InferenceRunner` propagate back to `LocalMessageFacet`, which logs the failure and flips the conversation to `.error` via `applyErrorState`. This matches legacy behaviour; once leases/barriers are in place we may replace it with a retry similar to the server-backed flow.
- **Server-backed pipeline** – `ChatClientError.sessionUnavailable` / `.sessionNotConnected` are treated as recoverable by both the facet and `ChatConversationFeature`. Other errors bubble up to `handleSubmissionFailure`, which transitions the conversation to `.error` and notifies observers.

## Outstanding Migration Work

The following checklist items are still open and will change the pipeline once implemented:

- **D3.R2** – Remove remaining `ProviderDescriptor` usage from infrastructure models (notably `InferenceRunner` and capability factories).
- **D4.R1–R5** – Migrate local inference onto `InferenceSessionsClient.withSession` + lease/barrier API, then drop the explicit provider snapshot from `InferenceRequest`.
- **D4.R6** – Rework `InferenceRunner` to depend solely on `CapabilitySessionsClient.withLlmSession`, eliminating `LegacySessionRegistry`.
- **D6** – Move realtime routes off `SessionsClient`, thread `ProviderSnapshot`/`SessionState` through websocket handlers, and align `ChatConversationFeature`’s realtime ingestion path with the new clients.
- **Testing (D7)** – Add integration coverage for cancel-on-disconnect, reconnect retries, and end-to-end realtime inference once the above migrations land.

## Usage Tips

- When calling into the server-backed facet or chat client, always supply the latest `SessionState` if available. The clients will sanity-check that the provider still matches before using it.
- For local inference, prefer fetching a session once (via `InferenceSessionsClient`) and passing it into `LocalMessageRequest.session` so the facet can avoid an extra `current` lookup. This also reduces the window for races until the lease API is ready.
- Disconnect hooks should route through `InferenceContextStore` / `ChatClient.cancelAllForConnection` instead of touching repositories directly—the stores already guard against reentrancy.

## Updating This Document

- Keep this file in sync with the migration checklist. After each Stage D milestone lands, add a short section summarising behaviour changes and note any new TODOs.
- Once Stage D completes and the legacy registry is removed, fold the relevant parts into `docs/architecture.md` and demote this file to a historical note.
