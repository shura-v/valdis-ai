# Workflow Session Architecture

Provider sessions remain actors that own transport state, but reducers now resolve
and use them through `WorkflowSessionsClient` instead of a central runtime.
Sessions encapsulate retries, buffering, and transport-specific policies so TCA
features stay focused on state while still emitting familiar `RuntimeEvent`
payloads.

## Goals

- Keep persistence behind `WorkflowStorageClient` while allowing multiple transport
  actors to run in parallel.
- Present a uniform façade (`WorkflowLLMSession`, `WorkflowTTSSession`,
  `WorkflowSTTSession`) regardless of whether the transport is remote or local.
- Centralise connection management, retries, buffering, and observability inside
  each session actor.

## Core concepts

### Session

An actor that owns the lifecycle of a transport channel. A session:

- Constructs and retains the concrete provider(s) it needs to expose capability
  protocols (e.g. `LLMProvider`).
- Serialises transport commands, applies retry/backoff logic, buffers work while
  reconnecting, and decides how to recover from failures.
- Vends capability interfaces to reducers via the closures on
  `WorkflowSessionsClient` while never mutating persistence directly.

Sessions are requested through `SessionFactory` by the live implementation of
`WorkflowSessionsClient`. The reducer holds on to the resulting lightweight handle
only for the duration of the effect that triggered the work.

### Provider

A lightweight adapter that translates capability methods into session commands.
Providers are constructed by the session and are not responsible for lifecycle
management. Each provider only deals with domain-level operations (send message,
list models, fetch history) and delegates transport concerns to its owning
session.

### Transport client

The low-level implementation detail (e.g. `RealtimeAgent`, HTTP client, local
process bridge) that performs network or IPC operations. The session hides this
client behind its own API, swapping implementations or injecting mocks without
changing provider interfaces.

## Lifecycle examples

### History synchronisation session

- Created when the app launches or when background refresh is required.
- Spins up a websocket via `RealtimeAgent`, subscribes to new conversations, and
  keeps an outbound queue for commands that must survive reconnects.
- Emits intents back to reducers via `RuntimeEvent` payloads that drive local
  effects.
- Exposes a `HistoryProvider` interface so features can request backfills or
  manual refreshes without opening a second transport.

### Conversation session

- Scoped to a specific conversation view.
- Shares the same session/provider contract but can optimise for short-lived
  bursts: smaller retry windows, minimal caching, per-conversation metrics.
- Exposes at least an `LLMProvider` so the reducer can stream responses while the
  user keeps the screen open.

### Local provider session (e.g. Ollama)

- No websocket, but still benefits from the standard session façade.
- Manages a command queue and retry policies for transient local failures.
- Emits progress and completion events just like remote sessions, so reducers stay
  transport-agnostic.

## Construction flow

1. A reducer requests a session through `WorkflowSessionsClient` for the desired
   capability.
2. The live client asks `SessionFactory` to build the session, injecting the
   appropriate transport client and configuration (backoff policy, buffering
   limits, metrics hooks).
3. The session constructs its provider(s) and returns protocol-conforming
   references.
4. Reducers call into the provider handle, which schedules work on the session’s
   actor queue and uses the transport client to execute it.
5. Results flow back as `RuntimeEvent` values so the reducer can update local UI
   state and, when necessary, trigger persistence via `WorkflowStorageClient`.

## RealtimeAgent positioning

`RealtimeAgent` remains the low-level websocket implementation but is no longer
visible outside sessions. Sessions that need realtime transport either instantiate
it directly or depend on a protocol abstraction. This isolates websocket concerns
from the capability layer and keeps local providers free from unnecessary
dependencies.

## Implementation notes

- Sessions should expose clear cancellation semantics so reducers can tear them
  down deterministically when scopes end.
- Metrics and logging hooks belong inside sessions to ensure consistent
  observability across transports.
- The factory that creates sessions currently lives alongside provider factories
  in `Storage`, but the dependency clients make it easy to move that logic into
  more focused modules as the container is decomposed.
