# Workflow sessions lifecycle

Capability reducers interact with providers through `WorkflowSessionsClient`. The
client wraps `SessionFactory` and vends lightweight handles that expose only the
operations each feature needs. This keeps transport lifetime scoped to the request
while avoiding shared global actors.

## Session instantiation

When a reducer needs to list models or probe connectivity it resolves a session:

```swift
let session = try await workflowSessions.resolveLLM(
    WorkflowLLMSessionRequest(descriptor: provider, secretOverride: nil)
)
let models = try await session.listModels()
```

The same pattern applies to STT and TTS workflows. Sessions are created on demand,
perform the requested work, and are discarded immediately afterwards.

## Consumers

- Setup features (`OllamaSetupFeature`, `ServerBackedSetupFeature`) use sessions to
  probe providers before persisting configuration changes.
- Selection reducers (`LLMSelectionFeature`, `WhisperSelectionFeature`,
  `TTSSelectionFeature`) fetch model metadata, download resources, and validate
  selections using the appropriate session handle.
- `SetupHealthWorkflowRunner` resolves sessions through the same client to reuse
  transport logic during diagnostics. 【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L1-L187】

By consolidating provider access behind `WorkflowSessionsClient`, the codebase keeps
transport concerns out of TCA reducers while maintaining explicit, testable effects.
