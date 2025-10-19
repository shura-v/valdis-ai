# Workflow Runtime Overview

`WorkflowRuntime` is the long-lived TCA-based runtime that orchestrates every capability workflow in the app. It owns the state machines that translate UI intents into concrete side-effects, dispatches transport calls to the active provider, and serialises all writes to the local database. This document captures how the runtime is put together today and where it is headed next.

## Responsibilities

- **Single writer** – `WorkflowRuntime` is the only actor that mutates persistence. Reducers emit `AppIntent` values, the runtime resolves the appropriate `GraphIntent`, and then performs the necessary writes through the repositories bundled in `AppDependencies`. This guarantees ordering and prevents UI features from racing on the same entities. The dependency hub is incidental—`AppDependencies` currently aggregates repositories and factories, but the runtime remains the singular author even as that container evolves. 【F:Valdis/Runtime/WorkflowRuntime.swift†L9-L189】
- **Capability hub** – LLM, STT, TTS, and future workflows all enter through the same `run(_:)` surface. Each intent family is mapped to dedicated handlers that coordinate provider transports, update caches, and emit `RuntimeEvent`s back to the reducers. 【F:Valdis/Runtime/WorkflowRuntime.swift†L15-L194】
- **LangGraph ready** – the runtime is the place where upcoming LangGraph runs will execute. By funnelling every effectful workflow through this actor we can swap specific handlers for LangGraph-powered implementations without touching the surrounding features.

## Intent flow

1. Features build strongly typed `AppIntent` payloads that represent user actions or background work (e.g. listing models, downloading voices, probing a provider). 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L206-L320】
2. `WorkflowRuntime` maps the payload into a graph intent for the relevant capability family and starts executing it inside an `AsyncStream`. 【F:Valdis/Runtime/WorkflowRuntime.swift†L18-L114】
3. Handlers orchestrate the active provider transport, persist mutations, and yield `RuntimeEvent`s describing progress and results. 【F:Valdis/Runtime/WorkflowRuntime.swift†L115-L194】
4. Reducers consume the events to keep ephemeral UI state in sync with the canonical data written by the runtime.

## Providers as transports

Providers (`LLMProvider`, `STTProvider`, `TTSProvider`) encapsulate all transport details. The runtime constructs them on demand through `AppDependencies`—or the slimmer factories that may replace it once responsibilities split—so that each handler can focus on sequencing work instead of managing networking or storage. As we fold server-backed providers into the same abstraction, all capabilities will follow an identical flow: runtime intent → provider transport → runtime persistence. 【F:Valdis/Runtime/WorkflowRuntime.swift†L132-L189】

### Provider sessions

Sessions become the primary façade the runtime works with. Each session owns the underlying transport state (websocket, HTTP client, local queue) _and_ constructs the provider implementations that expose capability protocols such as `LLMProvider` or the future `HistoryProvider`. The runtime asks a session factory for a concrete lifecycle (history sync, conversation-scoped, local-only) and then talks to the capability interfaces the session vends. Providers remain thin adapters: they translate capability calls into transport operations orchestrated by the session.

For server-backed transports the session manages the websocket lifecycle, retry/backoff policy, buffering, and reconnection awareness. It hides `RealtimeAgent` (or another transport client) behind a higher-level API so capability code can issue domain commands while the session serialises access and applies recovery policies. Local transports (e.g. Ollama) use the same contract with a lighter session implementation that still centralises retries, queuing, throttling, and observability.

Because sessions are independent actors, multiple lifecycles can coexist—long-lived history sync, per-conversation interactions, background maintenance—without violating the single-writer rule. Each session feeds its results back into `WorkflowRuntime` as intents, keeping persistence updates serialised while letting transport behaviour vary per session profile.

## History synchronisation

Realtime history (new chats, incoming messages, status updates) still relies on a long-lived listener, but that listener no longer writes directly to persistence. Instead, it translates each realtime event into an `AppIntent` and queues it through `WorkflowRuntime`, keeping the runtime the single writer while allowing history updates to trigger follow-up work in the active graph.

Existing services such as `ChatConversationService` already manage subscriptions via `RealtimeAgent`. By hardening them into a dedicated history runtime we gain:

- **Single-writer integrity** – every mutation travels through `WorkflowRuntime`, whether it originates from user interaction or from the server’s realtime feed.
- **Graph awareness** – history events become intents; when a new message arrives, the runtime can wake the corresponding workflow (or LangGraph run in the future) with full context instead of merely patching the cache.
- **Separation of concerns** – the history runtime listens and queues intents, while `WorkflowRuntime` owns ordering, persistence, and event emission back to features.

Both runtimes communicate exclusively through intents and `AppDependencies`, so they can collaborate without leaking implementation details into TCA features.

## Roadmap

- **LangGraph integration** – replace selected handlers with LangGraph runs while preserving the same intent/event contract.
- **Unified provider transports** – migrate server-backed providers so that every capability uses transport-first providers invoked by the runtime.
- **Server-backed URL contract** – provider setup screens persist validated `wss://` base URLs without the `/api/v1/realtime` suffix. UI components collect host/port/path fragments without showing the scheme, `WorkflowRuntime` appends the realtime suffix only when probing transports, runtime calls trust the stored base URL without re-validating it, and runtime events echo the canonical base URL back so the UI can derive how to present host and port defaults.
- **Dedicated history runtime** – package existing realtime services into a single actor that mirrors the storage that `WorkflowRuntime` updates, making the subscription story explicit in the architecture docs.
- **Dependency container shake-out** – dissolve or partition `AppDependencies` once provider construction and repository ownership are clarified, keeping `WorkflowRuntime` the exclusive writer while shrinking the global container.

Always refer to docs/CodeStyle.md when refactoring.

## Setup health workflow

The setup overlay that runs provider and model diagnostics now rides on a dedicated TCA feature backed by `SetupHealthWorkflowRunner`. The reducer (`SetupHealthCheckFeature`) drives UI state, while the runner performs sequential checks against the current selection and `AppSettings`, yielding `SetupHealthWorkflowEvent` values back through the dependency client. This keeps the UI free of ad-hoc `ObservableObject` view models and aligns the health check with the rest of the workflow-driven architecture. 【F:Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift†L1-L114】【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L1-L187】
