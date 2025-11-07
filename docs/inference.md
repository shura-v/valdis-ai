# Local Inference in Valdis

This note captures how the on-device (a.k.a. “local”) inference flow is wired
today, which actors participate, and how session lifecycle is coordinated. It
summarises the behaviour implemented during the Stage D4/D5 migration and is
meant to complement `docs/architecture/inference.md` (overview) and the task
checklists under `docs/tasks`.

The whole system targets a single user running the LLM locally on their Mac and
optionally driving it via a remote (e.g. iPhone) client. Realtime transport is
used purely as a control plane; streaming tokens are not delivered over the
wire.

## Key Components

- `LocalMessageFacet` — entrypoint for local submissions. Normalises user
  messages, persists them, flips the conversation state to `.streaming`, and
  delegates execution to `InferenceRunner`.
- `InferenceRunner` — orchestrates the active request. It acquires a lease via
  `CapabilitySessionsClient.withLlmSession`, calls
  `InferenceSessionsClient.runInference`, and writes the resulting
  `LlmResponseResult` into the repositories before returning.
- `InferenceSessionsClient` — thin façade over `CapabilitySessionsClient` that
  provides leasing (`withActiveSession`), request execution (`runInference`), and
  cancellation APIs with consistent session-state validation.
- `InferenceContextStore` — tracks the currently running task per conversation
  so disconnect hooks can cancel in-flight work. Connection identifiers are
  being phased out now that inference is fire-and-forget.
- `CapabilitySessionRegistry` — owns real session state and enforces the lease
  barrier when providers switch. The local pipeline never touches it directly;
  everything funnels through the clients above.

## Request Flow

1. Feature code constructs a `LocalMessageRequest`. If a recent `SessionState`
   is available (e.g. from realtime selection), it is passed alongside the
   payload.
2. `LocalMessageFacet.submit` writes the user messages, records the active task
   in `InferenceContextStore`, and calls `startResponse(request)`.
3. `startResponse` obtains a lease via
   `inferenceSessions.withActiveSession(.llm)` which returns a
   `SessionLease<LlmSession>` containing both the session handle and the
   validated `SessionState`. The facet prefers the `connectionId` carried by
   `request.session` (propagated from `CapabilitySessionsClient`), falling back
   to the websocket id only if no session snapshot was supplied. The state is
   revalidated before handing it to the runner.
4. `InferenceRunner.run` cancels any previous inference for the conversation,
   records the new inference metadata in `InferenceContextStore`, and dispatches
   the request through `runInference`.
5. `InferenceSessionsClient.runInference` issues `session.createResponse` and
   returns a single `LlmResponseResult`. The runner persists terminal messages,
   updates conversation state, and clears the inference context before
   completing.

The runner retries a handful of times if the lease becomes stale (provider
changed mid-flight), reacquiring the latest state each time. If the session is
irrecoverable we return an error and leave the conversation in `.error`.

## Cancellation & Disconnect

- `InferenceContextStore.cancel(conversationId:)` stops the outstanding task and
  removes the entry from its indices. The runner also clears the store whenever
  the task finishes or is cancelled.
- Local inference no longer registers before-disconnect hooks. Once a request
  starts, it runs to completion regardless of websocket state; reconnecting
  clients pick up the finished response through history sync.
- Provider switches initiated from realtime selection do not cancel the
  in-flight local inference. The runner continues with the lease it already
  holds; if the registry rotates the provider mid-flight we retry with the
  current snapshot and surface an error only if the handover fails repeatedly.

## Reconnections & `connectionId`

We explicitly decided not to tie inference execution to websocket `connectionId`
anymore. Requests are “send and forget”: once the conversation is marked
`.streaming`, the server finishes the inference and persists the result even if
the client reconnects. When the client comes back it performs a history sync and
retrieves the finished assistant message. This drastically simplifies the
pipeline:

- No connection→conversation map is needed inside `InferenceContextStore`.
- Lease acquisition always uses the current provider snapshot; we do not try to
  “chase” the disconnecting connection.
- Reconnects behave like cold starts — history replay brings the client back to
  the latest state.

Any future change to reinstating streaming would have to revisit this decision,
but for the single-user scope it keeps the system predictable.

## Error Handling

- If `runInference` throws `sessionUnavailable` or `sessionNotConnected`, the
  runner tries to reacquire a fresh lease (covering cases where the registry
  rolled the provider). Other errors surface back to the facet, which flips the
  conversation state to `.error` and emits a realtime failure event.
- Errors while persisting messages or emitting realtime notifications are logged
  but do not abort the pipeline — we keep the conversation in a consistent end
  state (either `.idle` with a response or `.error`).

## Testing

The local flow is covered by:

- `LocalMessageFacetTests` — ingestion, cancellation, and error propagation.
- `CapabilitySessionRegistryTests` — lease barrier and disconnect behaviour.
- `ChatClientTests` — ensures leased session validation paths stay in sync with
  the server-backed flow.
- `RealtimeRoutesIntegrationTests` — full realtime → facet → inference runner
  loops plus the legacy guard that rejects server-backed providers.

Run the focused suite via:

```bash
swift test --filter LocalMessageFacetTests
```

and the realtime smoke tests via:

```bash
swift test --filter RealtimeRoutesIntegrationTests
```
