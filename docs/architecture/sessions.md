# Session Architecture Overview

This note documents the current session infrastructure (CapabilitySessionRegistry and friends) as of November 2025. It serves as a reference while we transition the rest of Stage D and prepare to retire the monolithic `docs/architecture.md` file.

> **Scope.** Covers registry responsibilities, dependency clients, session state semantics, and disconnect handling. Inference/client specifics live in `./inference.md`.

## Core Building Blocks

- **CapabilitySessionRegistry** – owns the single live connection for each capability (`llm`, `stt`, `tts`). History no longer has its own capability: every history call reuses the active LLM session/transport, and `withHistorySession` simply proxies the shared websocket. Regardless of provider kind, the registry guarantees at most one active connection per capability; handshakes/periodic probes reuse that entry and rely on the underlying transport’s reconnect loop instead of spawning parallel sockets. When the selected provider changes, the registry transitions that capability through `.disconnecting → .idle` (or `.failed`) and only then establishes the replacement connection.
- **CapabilitySessionStateRegistry** – lightweight cache of `SessionState` snapshots. It mirrors the registry but focuses on structured state (`phase`, `provider`, `requiresConnection`, metadata) that can be replayed to UI/features without yielding the actual capability session.
- **CapabilitySessionsClient** – the public façade injected through `DependencyValues`. It combines the two registries: `current` and `observe` read from the state registry, while the various `with…Session` helpers proxy into the live registry.
- **Connection keys** – each capability keeps an internal `connectionId` (`connectionKey`) inside `CapabilitySessionStateRegistry`. `with{Llm,Stt,Tts}Session` captures that key before yielding and validates it again after fetching the `SessionState`, ensuring the session handle and state snapshot belong to the same lifecycle even without the old lease API.
- **Legacy registries** – the old `LegacySessionRegistry`/`SessionsClient` combo has been removed. All acquisition/teardown logic now goes through `CapabilitySessionRegistry` via the capability clients.
- **InferenceSessionsClient** – the inference-specific façade layered on top of `CapabilitySessionsClient`. It adds helpers for LLM leasing (`withSession`), events, and inference command shims. See `./inference.md` for details on how inference flows depend on it today.

## Connection lifecycle

- **One entry per capability.** `llm`, `stt`, and `tts` each keep a single `ConnectionEntry` that survives retries. Even when a handshake fails or a periodic probe errors, the registry leaves the entry in place (state flips to `.failed`) so the transport’s built-in reconnect flow can emit `.connected` and trigger `rehandshake…` without churn.
- **Server-backed retries.** Websocket transports own their reconnect loop (policy-driven delay). The registry only tears them down when the user explicitly resets or switches providers.
- **HTTP/on-device sessions.** These still reconstruct their connection entry on probe failures because there is no transport-level reconnect to rely on; tearing them down simply spins the next attempt on demand.

## SessionState Semantics

`SessionState` is the canonical summary of a capability session. Recent updates removed the `revision` counter and the exposed `connectionId`; consumers now reason about:

- `capability` – the capability the state belongs to (`.llm`, `.stt`, etc.).
- `provider` – optional `ProviderSnapshot` detailing the connected provider instance. `nil` means the session is offline or not yet acquired.
- `phase` – connection lifecycle (`.connecting`, `.connected`, `.disconnecting`, `.failed`, `.idle`).
- `requiresConnection` – indicates whether the underlying provider needs an active connection before requests succeed.
- `metadata` – capability-specific extras (currently used for speech-to-text/audio sessions).

The state registry streams `SessionState` values via `observe(capability:replayCurrent:)`. Consumers should treat the first emission as the latest cached snapshot (unless `replayCurrent: false`), then respond to subsequent transitions. The default `replayCurrent: true` is what most features use so UI state stays in sync immediately on subscription.

### Setup validity derives from SessionState

Setup screens no longer keep their own “is this provider configured?” flags. They render the raw form inputs and rely entirely on Selection + the streamed `SessionState` to decide whether a provider is usable. A submit (“Poke”) simply applies the selection; if the transport cannot connect, the resulting failure flows back through `SessionState.failure.displayMessage`, which the UI shows inline. This keeps reducers free of lifecycle logic and ensures every error comes from the same structured source.

-## Disconnect Handling

- Session teardown is entirely phase-driven. When the registry detects a provider switch or explicit reset it sets `SessionState.phase = .disconnecting`, giving observers a chance to clean up, then clears the provider and returns to `.idle`. The only time the intermediate phase is skipped is when the transport vanished (`reason == .networkLost`); in that case the registry clears state immediately.

Current consumers react purely to those streamed transitions:

- `HistoryPipelineActor` (`Valdis/Core/v2/History/HistoryPipeline.swift`) watches `CapabilitySessionsClient.observeHistory`, requests a reset whenever `.disconnecting` follows `.connected` (except for `reason == .networkLost`), and gates syncs on the app-settings “local realtime” flag.
- `ServerBackedMessageFacet` still tracks per-connection submissions, but session transitions now only clear that tracking; actual cancellations are user-driven (e.g., a new message replaces an in-flight response) rather than automatic.
- `LocalMessageFacet` and `InferenceContextStore` treat leases as self-contained: actor state tracks in-flight inferences, and provider changes surface through retries inside `InferenceRunner` rather than hook callbacks.
- Setup flows simply observe the latest `SessionState`. When UI dismisses or selection changes, the registry’s `.disconnecting → .idle` transition clears any outstanding provisioning work without extra registration.

## Using CapabilitySessionsClient

1. **Read state** – call `await capabilitySessions.current(.llm)` for a snapshot, or `for await state in capabilitySessions.observe(.llm)` / `observeHistory()` (which mirrors LLM state) to react to transitions.
2. **Borrow a live session** – wrap work inside `await capabilitySessions.withLlmSession { session in … }`. The registry automatically selects the active (or disconnecting) session using the task-local context, so callers never pass `connectionId`.
3. **Handle disconnects** – observe the streamed `SessionState` and respond to `.disconnecting` / provider changes inside your own actor or feature. Explicit hook registration has been removed; cleanup now flows entirely through those transitions.

### Common Pitfalls

- **Relying solely on `current`** – the value can go stale quickly. Prefer `with…Lease`/`withSession` when you need a live handle; leases already expose the current `SessionState`.
- **Ignoring `requiresConnection`** – some providers can handle offline submits, others cannot. Always read `SessionState.requiresConnection` before attempting to enqueue work, especially on reconnect.

## Migration & TODOs

- **Lease API** – use `CapabilitySessionsClient.with…Lease` helpers to obtain both the session and its `SessionState`. This replaces old `current(.llm)` lookups across inference and realtime flows.
- **ProviderSnapshot as source of truth** – all capability clients now operate on `ProviderSnapshot`/`SessionState`; the legacy `ProviderDescriptor` type has been removed.
- **Realtime rewrite (Stage D6)** – realtime routes now rely exclusively on `CapabilitySessionsClient`/`InferenceSessionsClient`, so websocket lifecycle management follows the same lease semantics as the rest of the app.
- **Documentation consolidation** – when `docs/architecture.md` is retired, fold the high-level orchestration overview into files under `docs/architecture/` and keep this note updated with each Stage D/E milestone.

## Updating This Document

- Add a short changelog entry whenever session responsibilities shift (new hooks, API shape, removal of legacy registries).
- Cross-link new architecture notes (history pipeline, realtime, keep-alive) once those documents live under the same directory.
