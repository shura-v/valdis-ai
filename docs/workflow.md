# Workflow runtime lifecycle

This document tracks how the runtime collaborates with capability sessions after the
session factory refactor.

## Session instantiation

`WorkflowRuntime` resolves capability providers directly through `SessionFactory`. Each
LLM intent requests a transient `ProviderSession<LLMProvider>` via
`sessionFactory.get(...)`, performs the required transport work inside
`withProvider`, and then releases the session once the handler finishes. This keeps
transport lifetimes scoped to the intent execution and avoids sharing websocket or HTTP
clients across concurrent workflows.

```swift
let session = try await resolveLLMSession(descriptor: payload.provider, secretOverride: nil)
let models = try await session.withProvider { provider in
    try await provider.listModels()
}
```

`AppDependencies` no longer owns a session factory. Callers that need one construct a
`SessionFactory` explicitly and pass it into the runtimes that require provider access.

## Consumers

- `WorkflowRuntime` accepts a `SessionFactory` (or creates its own) and resolves a new
  LLM provider session for every list/probe/configure handler. There is no shared
  `LLMSetupSession` actor anymore; the runtime interacts with providers solely through
  factory-issued sessions.
- `SetupHealthWorkflowRunner` follows the same contract. It requires a
  `SessionFactory`, resolves the active provider when running checks, and uses the
  resulting session to list models. Health diagnostics therefore execute with the same
  transport semantics as runtime intents.

This arrangement keeps provider construction inside the session factory while letting the
runtime and supporting workflows remain agnostic about transport state.
