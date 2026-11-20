# Inference: execution and ownership

[Local chat and realtime inference paths (HTML)](inference-paths.html) · [Diagram source (JSON)](inference-paths.json)

## Execution contract

- In production, [`LlmCapabilityFactory.live`](../../Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift) supplies Apple and the Ollama, OpenAI-compatible and Anthropic adapters for execution by `InferenceRunner`. The separate `ProviderKind.http` implementation uses `LlmSession` and AnyLanguageModel on fixtures; the live factory does not select it. See [prompt, history and HTTP contracts](../inference.md) for the behaviour and verification scope.
- In server-backed chat, WebSocket carries commands and events. The server executes inference with its selected provider, prepares the prompt and publishes summary checkpoints and conversation state. The client can [use server settings or send its selected model and parameters](../../ValdisTests/v2/Chat/ChatConversationFeatureTests/ChatConversationFeatureHistoryTests+InferenceOwnership.swift); it does not assemble the server's context or generate the response. Local chat on the server does not connect to its own socket.
- Each capability has [one active session](sessions.md). `SessionState.phase` describes its availability; the previous session is torn down before a replacement connects. Replacement is scoped to one conversation; a duplicate message ID does not request a replacement. See the [turn lifecycle contract](../../openspec/changes/any-language-model/specs/http-llm-generation/spec.md#requirement-http-turn-lifecycle) for the required ordering of replacement and publication. Stop is explicit; losing the client's socket is not a request to stop server inference.

On Stop, `conversation.updated` still carries the full `conversation` DTO and adds `payload.state_only: true`. If the client already has the conversation, it applies only `state`, `last_error_message` and `last_app_error_code`. A delayed Stop therefore preserves a newer title, including a cleared title. A missing record is imported from the full DTO. An absent or `false` flag keeps the full-import behavior; older clients ignore the flag.

## Ordering & Pending Flush Guard Rails

- The client saves a user's message in its own SwiftData store before waiting for the network. Each device writes its own store; connected clients receive server-side changes, including those made in local chat. [Durable history sync](history.md) exchanges changes by cursor, including edits and deletions; the server deduplicates messages by ID. Sending is a UI indicator, separate from the server's `.idle`, `.streaming` or `.error` state.
- History sync alone never starts inference. After a send or retry requests a response, the client waits for successful sync, including any deferred pass. It requests a response only if the selected provider still matches, the required session is connected, the last durable message is from the user and the conversation is not already streaming.
- After a transport drop the client syncs again on reconnect to pick up the server's result. An unavailable session defers response creation; a failed sync is shown to the user and does not trigger a fallback response. See [reconnect and resume checks](../../ValdisTests/v2/Chat/ChatConversationFeatureTests/ChatConversationFeatureHistoryTests+ResumeExecution.swift).
