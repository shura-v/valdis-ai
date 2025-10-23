# Phase 3 checklist — parallel session stack

> Track progress here while building the v2 session/runtime skeleton. Keep the
> legacy UI untouched until the entire checklist flips green.

> ### Reminder — run this mini pre-flight before coding
> - [ ] Ensure Swift 6 `-warn-concurrency` stays clean (closure sendability,
>       no cross-actor non-`Sendable` escapes).
> - [ ] `SessionKey` lives as a dedicated type with hash/equality unit tests.
> - [ ] `ProviderError.unsupportedCombination(StorageKind, ConnectionType)` logs
>       at warn level and surfaces unsupported pairings.
> - [ ] Session streams emit a single `.error` before finishing, use a
>       dropping-oldest buffer, and wire cancellation through `CancelID`.

## 1. Session registry actor
- [x] Implement `SessionRegistry` under `Valdis/Core/v2/Sessions/SessionRegistry.swift`.
- [x] Key lookups by `(capability, providerID, baseURL, connectionType)` using a
      dedicated `SessionKey` type.
- [x] Maintain reference counts and tear sessions down when the last client
      releases them.
- [x] Add unit tests that cover key hashing/equality, ref-count increments,
      teardown on release, and CancelID reuse cancelling previous subscriptions.

## 2. Capability protocols
- [x] Define `LlmCapability`, `SttCapability`, and `TtsCapability` protocols under
      `Valdis/Core/v2/Capabilities/` with async APIs for model listing, inference,
      lifecycle control, and stream observation. Inference commands accept the
      same typed parameter structs used by selection flows (`LLMParams?`,
      `STTParams?`, `TTSParams?`). `LlmCapability.createResponse(_:)` kicks off
      inference work while the long-lived `events()` stream continues to emit
      multiplexed `LlmSessionEvent` values. STT keeps only
      `SttTranscriptionRequest` plus idempotent `startTranscribe` /
      `endTranscribe` commands because the WhisperKit-backed launch does not
      require richer DTOs yet.
- [x] Include `StorageKind`-specific helpers (`downloadModel`,
      `ensureModelAvailable`, `pullModel`) so reducers interact with storage
      semantics instead of raw providers.
- [x] Ensure all exposed payloads leverage the typed v2 events and codec
      structures—no legacy DTOs.
- [x] Add a single adapter-level `switch` per capability that routes provisioning
      by `StorageKind` and lifecycle logic by `ConnectionType`, throwing a typed
      `.unsupportedCombination` for unsupported permutations.
- [x] Keep capability protocols modular through optional “facets” such as
      `ModelProvisioning` and `LlmConversationsFacet`, avoiding monolithic
      inheritance trees.
- [x] Guarantee every public payload/enum is `Sendable & Equatable`; reserve
      `@MainActor` for UI-facing helpers only.

## 3. Session actors
- [x] Create `LlmSession`, `SttSession`, and `TtsSession` actors that depend on
      the capability protocols.
- [x] Inject the correct capability implementation via a factory resolved from
      dependencies.
- [x] Wrap `AsyncStream` lifecycles in cancellable helpers so TCA reducers can
      subscribe with `CancelID`s.
- [x] Accept `SessionPolicy` (timeouts, backoff, keep-alive) alongside each
      capability so features stay branch-free.
- [x] Document and implement stream behaviour: deliver a single `.error` then
      finish on failure/cancel, and configure buffering (e.g. `droppingOldest`).

## 4. Conversation authority + facet
- [ ] Extend `ProviderDescriptor` with `conversationAuthority` (server when
      `providerKind == .serverBacked`, otherwise client).
- [ ] Introduce optional `LlmConversationsFacet` for providers that manage
      conversations remotely.
- [ ] Implement real create/delete logic for server-backed providers; supply
      no-op implementations elsewhere and keep routing inside a single
      adapter-level `switch` on `providerKind`.
- [ ] Ensure facet calls are idempotent so retries or reconnects do not
      duplicate conversations and queue `ConversationOp` values for replay after
      reconnect; other provider kinds remain no-op.

## 5. Transport adapters
- [ ] Define `WebSocketConnection`, `RestConnection`, and `LocalExecutor`
      protocols.
- [ ] Ensure websocket transports emit `ServerBackedSessionEvent` exclusively and
      leverage `ServerBackedCodec` for JSON interop.
- [ ] Provide stub implementations (or fakes) so Phase 3 tests can run without
      hitting the network.
- [ ] Surface provisioning progress via a uniform `ProvisionEvent` stream; inside
      transports you may branch, but reducers receive the single enum.
- [ ] Log and throw `ProviderError.unsupportedCombination(StorageKind,
      ConnectionType)` whenever a transport cannot honour the requested pairing.

## 6. Bridging (follow-up)
- [ ] After the new interfaces stabilise, add adapters that wrap the existing
      `ServerBackedProvider`/`OllamaProvider`/`AppleTTSProvider`/`WhisperProvider`
      actors to satisfy the v2 protocols without rewriting transports yet.

## Acceptance for Phase 3
- [ ] Project compiles with the new v2 sessions registered in DI (but unused by
      default).
- [ ] `SessionRegistry` shares mocked sessions and releases them when reference
      counts drop to zero.
- [ ] Capability protocols drive the session actors and expose typed event
      streams.
- [ ] Conversation create/delete commands route through the facet for
      `.serverBacked` providers while client-led ones stay local.
- [ ] Tests cover registry reference counting, CancelID reuse, facet idempotence
      (including queued replays), standardised stream termination, and the
      `StorageKind` helper flow
      (progress propagation, idempotent local ensures, `.unsupportedCombination`
      coverage).

> **P.S.** Compiler hint: avoid `optional.map {}` when erasing async callbacks.
> Write the closure explicitly, keep parameters typed as `any Sendable`, and
> add `@MainActor` on call sites that touch UI.
