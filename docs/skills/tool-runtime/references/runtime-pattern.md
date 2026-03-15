# Tool Runtime Pattern

This reference captures the current tool architecture used by `current_date_time` and `nearby_places`.

## Source of truth

- Tool definition lives in the shared catalog/registry.
- Persistence uses stable `id`.
- Runtime execution and merge policy use stable tool `name`.
- UI uses `displayName` and descriptive text only.

## Ownership

- Tool-specific business logic belongs inside the tool implementation.
- Permission and platform checks belong inside the tool or a thin adapter used by the tool.
- Lifecycle ownership belongs to the runtime path:
  `InferenceRunner`, distributed broker, transport observer, and session coordinator.
- Session-level policy uses advertised snapshots and connection state, not tool-specific branching.

## Merge policy

- Global `useTools` gates all tool usage.
- Client-advertised tools are session-scoped state from `client.tools.updated`.
- If a client tool and a host-local tool share the same runtime `name`, the client tool wins.
- If the client explicitly advertises a known tool as disabled, the host must not silently substitute its own local tool with the same name.
- `useServerTools` only allows host-local tools to participate; it does not change client snapshot ownership.
- MCP/server-local/client-local sources must converge into one runtime catalog before provider execution.

## Execution contracts

- Tool boundary returns one of:
  - `success(result)`
  - `recoverable(result, appError)`
  - `fatal(appError)`
- Inside app/runtime code, errors are represented only by `AppError`.
- `RealtimeErrorPayload` is transport serialization of an already-formed `AppError`, not a second business mapper.

## Provider loop

- Provider-facing tool loop works on normalized inference events.
- `toolCall` is non-terminal and response-scoped.
- Runtime executes the tool, appends the result back, and continues the same response.
- Tool-enabled provider paths must not degrade into empty assistant-message failures when the model actually emitted a tool call.

## Distributed execution

- Host delegates client-owned tools through:
  - `tool.execute.request`
  - `tool.execute.result`
  - `tool.execute.abort`
- Host-side surrogate execution for client-advertised tools is forbidden.
- Request correlation is request-scoped; business truth is not.
- Sticky abort is required so `abort` that arrives before delayed `request` still suppresses late execution.

## Skip and cancel semantics

- `conversation.tools.skip` is conversation-level product intent.
- It skips current and future tool usage for the active inference without cancelling the whole inference.
- Skip returns neutral tool outcomes where appropriate.
- Non-skip cancellation/timeout of a remote tool uses `tool.execute.abort`.

## Tests expected for a new tool

- Catalog/schema test.
- Live dispatch test.
- Tool-specific outcome mapping test.
- End-to-end `toolCall -> execute -> append-back -> completed` test for at least one provider path.
- Distributed request/result/abort coverage if the tool is client-advertised.

## Canonical examples

- `current_date_time`: minimal successful live tool.
- `nearby_places`: first full useful tool with permissions, structured result, recoverable outcomes, and V2 contract alignment.
