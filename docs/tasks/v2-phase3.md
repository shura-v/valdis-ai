# Phase 3 checklist — parallel session stack

> Track progress here while building the v2 session/runtime skeleton. Keep the
> legacy UI untouched until the entire checklist flips green.

## 1. Session registry actor
- [ ] Implement `SessionRegistry` under `Valdis/Core/v2/Sessions/SessionRegistry.swift`.
- [ ] Key lookups by `(capability, providerID, baseURL, connectionType)`.
- [ ] Maintain reference counts and tear sessions down when the last client
      releases them.

## 2. Capability protocols
- [ ] Define `LlmCapability`, `SttCapability`, and `TtsCapability` protocols under
      `Valdis/Core/v2/Capabilities/` with async APIs for model listing, inference,
      cancellation, and stream observation.
- [ ] Include `StorageKind`-specific helpers (`downloadModel`,
      `ensureModelAvailable`, `pullModel`) so reducers interact with storage
      semantics instead of raw providers.
- [ ] Ensure all exposed payloads leverage the typed v2 events and codec
      structures—no legacy DTOs.
- [ ] Add a single adapter-level `switch` per capability that routes provisioning
      by `StorageKind` and lifecycle logic by `ConnectionType`, throwing a typed
      `.unsupportedCombination` for unsupported permutations.

## 3. Session actors
- [ ] Create `LlmSession`, `SttSession`, and `TtsSession` actors that depend on
      the capability protocols.
- [ ] Inject the correct capability implementation via a factory resolved from
      dependencies.
- [ ] Wrap `AsyncStream` lifecycles in cancellable helpers so TCA reducers can
      subscribe with `CancelID`s.

## 4. Conversation authority + facet
- [ ] Extend `ProviderDescriptor` with `conversationAuthority` (server when
      `connectionType == .serverBacked`, otherwise client).
- [ ] Introduce optional `LlmConversationsFacet` for providers that manage
      conversations remotely.
- [ ] Implement real create/delete logic for server-backed providers; supply
      no-op implementations elsewhere.

## 5. Transport adapters
- [ ] Define `WebSocketConnection`, `RestConnection`, and `LocalExecutor`
      protocols.
- [ ] Ensure websocket transports emit `ServerBackedSessionEvent` exclusively and
      leverage `ServerBackedCodec` for JSON interop.
- [ ] Provide stub implementations (or fakes) so Phase 3 tests can run without
      hitting the network.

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
- [ ] Tests cover registry reference counting, facet calls, and the
      `StorageKind` helper flow (progress propagation, idempotent local ensures,
      `.unsupportedCombination` coverage).
