# Workflow runtime lifecycle

This document tracks how the runtime collaborates with capability sessions after the
session factory refactor.

## Session instantiation

`WorkflowRuntime` creates a fresh `LLMSetupSession` every time it handles an LLM graph
intent. The runtime stores a factory closure rather than a concrete session instance, so
handlers call `makeLLMSetupSession()` immediately before invoking capability methods.
This keeps session lifetimes scoped to the handler execution and avoids sharing
transport actors across concurrent workflows.

```swift
let llmSession = makeLLMSetupSession()
let models = try await llmSession.listModels(descriptor: payload.provider)
```

`AppDependencies` now exposes `makeLLMSetupSession()` to mirror this behaviour,
allowing both the runtime and setup workflows to build isolated sessions on demand.

## Consumers

- `WorkflowRuntime` resolves the closure during initialisation and uses it in each LLM
  handler to probe providers, list models, and validate configuration without retaining a
  long-lived session instance.
- `SetupHealthWorkflowRunner` follows the same pattern. It accepts an optional factory
  but defaults to `AppDependencies.makeLLMSetupSession()`, ensuring health checks always
  use a dedicated session for each run.

This arrangement keeps provider construction inside sessions while letting the runtime
and supporting workflows remain agnostic about transport state.
