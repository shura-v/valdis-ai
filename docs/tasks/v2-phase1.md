# v2 Session Stack — Phase 1 task

## Goal
Stand up the transport-agnostic event layer under the `v2` namespace without touching the existing UI. The deliverable is a typed codec, session event enum, and dependency surface that reducers can start integrating once the parallel stack matures.

## Scope
- Leave all legacy `RealtimeEvent` code paths untouched.
- Add all new source files under `Valdis/Core/v2/...`.
- Register new dependencies in `DependencyValues` but keep their live values as no-ops.
- Provide a cancellable AsyncStream surface that reducers can subscribe to with a `CancelID`.

## Acceptance checklist
- [ ] `ServerBackedKind`, `ServerBackedEnvelope`, `ServerBackedEvent`, and `ServerBackedSessionEvent` exist under `v2` and conform to `Codable`/`Sendable`/`Equatable` where applicable.
- [ ] `ServerBackedCodec` performs bidirectional transforms and downgrades unknown kinds to `.unknown` without throwing.
- [ ] `V2LlmSessionClient` returns an `AsyncStream<ServerBackedSessionEvent>` and ships as a no-op default implementation.
- [ ] Reducer-level tests cover cancelling a subscription that uses the new client to ensure we do not leak work when `CancelID` is reused.

## Out of scope
- Wiring transports, retries, optimistic persistence, or history sync.
- Moving existing reducers or features to the new dependencies.
- Touching SwiftUI views.

Document progress in `docs/session-migration-plan.md` as phases complete.
