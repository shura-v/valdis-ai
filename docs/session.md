# Workflow Session Architecture

This document captures the target design for provider sessions that the runtime will adopt. It is written as an implementation-ready blueprint so the transport layer can converge on the new lifecycle without ambiguity.

## Goals

- Keep `WorkflowRuntime` the single writer of persistence while allowing multiple long-lived transports to run in parallel.
- Make sessions the primary façade that features and workflows interact with, regardless of whether the transport is remote or local.
- Centralise connection management, retries, buffering, and observability in one place per transport lifecycle.

## Core concepts

### Session

An actor that owns the lifecycle of a transport channel. A session:

- Constructs and retains the concrete provider(s) it needs to expose capability protocols (e.g. `LLMProvider`, upcoming `HistoryProvider`).
- Serialises all transport commands, applies retry/backoff logic, buffers work while reconnecting, and decides how to recover from failures.
- Emits intents back to `WorkflowRuntime` instead of mutating persistence directly, keeping the single-writer contract intact.
- Vends capability interfaces (`LLMProvider`, `HistoryProvider`, etc.) to `WorkflowRuntime` so the runtime never instantiates providers on its own.

Sessions are requested through explicit factories, e.g. `HistorySyncSessionFactory` or `ConversationSessionFactory`. The runtime picks the profile it needs and holds on to the resulting session for as long as the workflow requires.

### Provider

A lightweight adapter that translates capability methods into session commands. Providers are constructed by the session and are not responsible for lifecycle management. Each provider only deals with domain-level operations (send message, list models, fetch history) and delegates transport concerns to its owning session.

Because sessions decide which providers to build, they can vend multiple capabilities backed by the same transport instance. For example, a realtime session can return both `LLMProvider` and `HistoryProvider` interfaces bound to the same websocket.

### Transport client

The low-level implementation detail (e.g. `RealtimeAgent`, HTTP client, local process bridge) that actually performs network or IPC operations. The session hides this client behind its own actor API, swapping implementations or injecting mocks without touching provider interfaces.

## Lifecycle examples

### History synchronisation session

- Created when the app launches or when background refresh is required.
- Spins up a websocket via `RealtimeAgent`, subscribes to new conversations, and keeps an outbound queue for commands that must survive reconnects.
- Converts incoming realtime events into `AppIntent` values and submits them to `WorkflowRuntime`.
- Exposes a `HistoryProvider` interface so features can request backfills or manual refreshes without opening a second transport.

### Conversation session

- Scoped to a specific conversation view.
- Shares the same session/provider contract but can optimise for short-lived bursts: smaller retry windows, minimal caching, per-conversation metrics.
- Exposes at least an `LLMProvider` so the runtime can stream responses while the user keeps the screen open.

### Local provider session (e.g. Ollama)

- No websocket, but still benefits from the standard session façade.
- Manages a command queue and retry policies for transient local failures.
- Emits intents for completed generations or errors just like remote sessions, so the runtime stays transport-agnostic.

## Construction flow

1. `WorkflowRuntime` asks a factory for a session profile (history sync, conversation, local background, etc.).
2. The factory builds the session, injecting the appropriate transport client (`RealtimeAgent`, HTTP adapter, local bridge) and configuration (backoff policy, buffering limits, metrics hooks).
3. The session constructs its provider(s) and returns protocol-conforming references to the runtime.
4. Features dispatch intents through the runtime, which delegates to the capability interface. The provider forwards the call into the session, which schedules work on its actor queue and uses the transport client to execute it.
5. Results flow back as intents emitted by the session, keeping persistence updates inside the runtime.

## RealtimeAgent positioning

`RealtimeAgent` remains the low-level websocket implementation but is no longer visible outside sessions. Sessions that need realtime transport either instantiate it directly or depend on a `RealtimeTransport` protocol abstraction. This isolates websocket concerns from the capability layer and keeps local providers free from unnecessary dependencies.

## Implementation notes

- Sessions should expose clear cancellation semantics so the runtime can tear them down deterministically when scopes end.
- Metrics and logging hooks belong inside sessions to ensure consistent observability across transports.
- The factories that create sessions live alongside provider factories today (`AppDependencies`) but can be moved into more focused modules as the dependency container is decomposed.

## Current adoption

- Setup workflows now resolve LLM providers via `SessionFactory`, mirroring how the runtime lists models and probes transports without retaining long-lived actors. 【F:Valdis/Runtime/WorkflowRuntime.swift†L132-L462】【F:Valdis/Runtime/SessionFactory.swift†L1-L200】【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L1-L260】

This design positions sessions as the durable transport orchestrators, lets providers stay slim, and keeps the runtime in control of application state.
