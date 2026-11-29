# Tools Architecture Overview

This note documents the current tools architecture in Valdis as of April 2026. It captures the working model that emerged from the incremental tool-loop rollout and the follow-up cleanup tasks, so we have one place that describes ownership, runtime flow, and policy boundaries.

> **Scope.** Covers tool policy, advertised snapshots, runtime ownership, distributed execution, skip semantics, and the current live tool model. Tool-specific business contracts live in the individual task notes and implementations.

## Why This Exists

The tools system was implemented incrementally:

- settings and persisted tool policy;
- session-level `client.tools.updated`;
- host-side tool loop;
- client-owned execution round-trip for realtime;
- first live tools (`current_date_time`, `nearby_places`);
- follow-up rules like `skip tools` and `device-only`.

That rollout was correct, but the source of truth ended up spread across multiple completed tasks. This document summarizes the current architecture and the intended ownership model without repeating the implementation history inline.

Related task history:

- [docs/tasks/done/tools.md](/Users/super/git/valdis-swift/docs/tasks/done/tools.md)
- [docs/tasks/done/tools-v2.md](/Users/super/git/valdis-swift/docs/tasks/done/tools-v2.md)
- [docs/tasks/done/tools-skip.md](/Users/super/git/valdis-swift/docs/tasks/done/tools-skip.md)
- [docs/tasks/done/current-date-time-tool.md](/Users/super/git/valdis-swift/docs/tasks/done/current-date-time-tool.md)
- [docs/tasks/done/nearby-places-tool.md](/Users/super/git/valdis-swift/docs/tasks/done/nearby-places-tool.md)
- [docs/tasks/done/device-tools.md](/Users/super/git/valdis-swift/docs/tasks/done/device-tools.md)
- [docs/research/tools.md](/Users/super/git/valdis-swift/docs/research/tools.md)

## Core Model

The system is split into five layers. Each layer has a narrow responsibility.

### 1. Tool Definition and Availability

This layer defines what a tool is:

- stable identity for persistence;
- canonical runtime name;
- display metadata;
- input schema;
- system instruction, if needed;
- execution policy;
- session-specific availability.

This layer does not own:

- active execution;
- transport;
- provider append-back;
- cancel or revoke policy.

Current code anchors:

- [ClientTool.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Tools/ClientTool.swift)
- [ClientToolRegistry.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Tools/ClientToolRegistry.swift)
- [ClientToolDefinitionCatalog.swift](/Users/super/git/valdis-swift/Valdis/Core/Types/ClientToolDefinitionCatalog.swift)

Important rules:

- `id` is the persistence identity.
- `name` is the canonical runtime and protocol identity.
- Merge, admission, and distributed execution all operate on `name`, not `display_name`.
- Availability is computed per tool. The coordinator does not know tool-specific permission logic.

### 2. Advertised Snapshot

The client does not expose “current settings” directly to the host runtime. Instead it publishes a session-level advertised snapshot through `client.tools.updated`.

That snapshot is the source of truth for:

- which client-owned tools are currently advertised;
- which of them are enabled for future admission;
- which metadata the host can rely on during distributed execution.

This is intentionally narrower than app settings:

- persisted settings express user intent;
- the advertised snapshot expresses current effective runtime availability for the active connection.

Important rule:

- the last successfully advertised snapshot is the truth for admission;
- changing settings or permissions affects future admission only after the snapshot refresh succeeds.

### 3. Client Lifecycle Owner

There is one lifecycle owner for client-owned tool execution on the client side.

Responsibilities:

- observe and publish advertised snapshots;
- store the last advertised snapshot for the active session;
- accept or reject inbound `tool.execute.request`;
- track active executions;
- serialize and return `tool.execute.result` or error payloads;
- react to conversation-level skip.

This owner must not absorb:

- tool-specific availability rules;
- provider-specific append-back logic;
- transport-independent business behavior of individual tools.

Current code anchor:

- [ClientToolsSessionCoordinator.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/ClientToolsSessionCoordinator.swift)

### 4. Host Distributed Execution Broker

The host has a separate owner for distributed execution plumbing in realtime flows.

Responsibilities:

- send `tool.execute.request`;
- correlate `request_id`, `tool_call_id`, and `tool_name`;
- wait for remote completion;
- apply timeout and remote abort behavior;
- return a normalized `ToolExecutionOutcome` back into the host tool loop.

This broker must not decide:

- whether a tool should have been advertised;
- why a tool is available or unavailable;
- tool business logic;
- provider continuation behavior.

Current code anchor:

- [ClientToolExecutionBroker.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/ClientToolExecutionBroker.swift)

### 5. Tool Loop and Tool Implementation

The runtime tool loop lives in inference orchestration.

Responsibilities:

- parse provider tool-call output;
- execute tools locally or through the realtime broker;
- append tool results back to the provider in provider-native format;
- continue the inference loop until terminal completion, cancellation, or failure.

Current code anchors:

- [HttpLlmCapability+Session.swift](../../Valdis/Core/v2/Capabilities/HttpLlmCapability+Session.swift) and [HttpLlmToolDelegate.swift](../../Valdis/Core/v2/Capabilities/HttpLlmToolDelegate.swift) — for `.http`, tool loops run inside `HttpLlmCapability.complete(_:executeTool:)` via `AnyLanguageModel` and `HttpLlmToolDelegate`, calling into `ConversationToolExecution` / `ToolExecutorClient`.
- [InferenceRunner+ToolLoop.swift](../../Valdis/Core/v2/Inference/InferenceRunner+ToolLoop.swift) — remains for `.apple` and legacy runner tool-loop paths.

Actual tools are just business implementations. They validate input, call platform APIs, map failures into `AppError`, and produce structured results.

Current live tools:

- [CurrentDateTimeTool.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Tools/CurrentDateTimeTool.swift)
- [NearbyPlacesTool.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Tools/NearbyPlacesTool.swift)

## End-to-End Flow

The normal runtime flow is:

1. User changes tool policy in Settings.
2. The client builds an effective snapshot from persisted intent plus live availability.
3. The client publishes `client.tools.updated` after handshake and on relevant changes.
4. The host merges the available tool catalog for the inference request.
5. The provider emits a tool call.
6. The tool loop executes the tool locally or through distributed realtime execution.
7. The tool result is appended back to the provider.
8. The provider continues the response until terminal completion.

In practice there are two execution paths.

### Local Path

- For `.http`, `LocalMessageFacet+Http` passes a tool closure into `HttpLlmCapability.complete(_:executeTool:)`, where `AnyLanguageModel` + `HttpLlmToolDelegate` invoke `ConversationToolExecution` (`ToolExecutorClient`).
- For `.apple` (and legacy runner paths), `InferenceRunner` calls `ConversationToolExecution` (`ToolExecutorClient`) directly.
- No distributed broker is involved.
- Device-context tools run on the same runtime that owns the conversation.

### Realtime / Server-Backed Path

- The host merges client-advertised tools with host-local runtime tools according to the current request context.
- If the selected tool is client-owned, the host does not execute a surrogate copy locally.
- The host sends `tool.execute.request`.
- The client executes the tool locally and returns `tool.execute.result`.
- The host appends the result back to the provider and continues the loop.

This preserves the invariant that client-owned execution stays on the client device context.

## Merge and Admission Rules

The runtime catalog is built in a simple order:

1. `remoteClient`
2. local tools for the current runtime, if allowed by the request context
3. `mcp`, when that mode is active (see [MCP](#mcp))

Important rules:

- global tools enablement gates the whole runtime first;
- client tools win on name conflicts;
- if the client explicitly advertises a known tool as disabled, the host must not silently reintroduce a server-local tool with the same runtime name;
- admission for inbound distributed execution uses the advertised snapshot, not raw settings.

## MCP

MCP tools come only from remote HTTP sources listed in `mcp.json`; an entry with `command` reports an explicit config error.

### Catalog Owner

`MCPToolCatalog` (actor) owns MCP source rows for the local runtime, independent of Tools setup:

- `reload()` rereads `mcp.json`, reconciles stored authorization, and inspects every enabled source;
- the per-source enabled preference is stored in `mcpDisabledServers` (`[String]` of disabled server names); new sources are enabled, disabled sources are not inspected and keep their authorization;
- every inspection gets a fresh row-owned `inspectionID`, so results from replaced or cancelled work are dropped;
- runtime selection follows the selected LLM provider (`MCPRuntimeSelectionDriver`): `.server` pauses local inspection and keeps rows, `.local` reloads `mcp.json`;
- Tools setup only renders catalog rows and forwards Reload, Sign in, Sign out, and enable commands.

### Naming

Tools of ready sources are advertised as `<serverName>__<toolName>`. Invalid or conflicting names are not advertised but stay visible in the source row.

`advertisedTools()` returns nothing under a server runtime. In `LocalMessageFacet.runtimeToolCatalog`:

- UI requests get enabled local tools followed by MCP tools;
- realtime requests get MCP tools only with server tools enabled; client tools win on a name conflict.

### Execution Path

1. `ToolExecutorClient.live` resolves registry tools first; an unknown name goes to `MCPToolCatalog.call(_:)`.
2. The catalog finds the advertised entry; `nil` means the name belongs to no MCP source (unknown tool). A name with a known `<serverName>__` prefix whose source is disabled, not ready, or server-owned fails with `.mcp(.toolUnavailable)`.
3. `MCPToolSourceOperation.call` opens a per-call session with the stored sign-in, sends `tools/call`, and disconnects on success, failure, and cancellation.
4. Content becomes text, with `[type mimeType]` lines for non-text content. `isError == true` is a recoverable outcome with `.mcp(.toolCallReturnedError)`.
5. Failures carry `server` and `tool` details; `.mcp(.authorizationRequired)` also moves the row to Not authorized.

### Credentials

OAuth credentials are stored in the Keychain per source definition by `MCPAuthorizationTokenStorage` (SDK `TokenStorage` over `SecretRepo`) and restored after relaunch. `MCPAuthorizationRegistry` owns per-source authorization contexts; Sign out and config changes invalidate them and delete the stored credentials.

Current code anchors:

- [MCPToolCatalog.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/MCP/MCPToolCatalog.swift)
- [MCPToolSourceOperation.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/MCP/MCPToolSourceOperation.swift)
- [MCPAuthorizationRegistry.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/MCP/MCPAuthorizationRegistry.swift)
- [MCPAuthorizationTokenStorage.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/MCP/MCPAuthorizationTokenStorage.swift)
- [ToolExecutorClient+Live.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Tools/ToolExecutorClient+Live.swift)

## Error Contract

`AppError` is the only app/runtime error model for tools.

Rules:

- tools do not invent separate runtime error types;
- system and framework errors must be mapped to `AppError` at the nearest boundary;
- runtime lifecycle failures and business/tool failures both flow through `AppError`, with more specific `AppErrorCode` cases when the generic codes are too broad.

User-facing behavior follows the standard app contract:

- UI surfaces the `summary` and `recovery`;
- raw `NSError.localizedDescription` is not the UI contract.

## Skip Semantics

`Skip tools` is a conversation-level product action, not a request-scoped transport action.

Current direction:

- skip state is owned by the active inference for a `conversation_id`;
- new tool calls in that inference do not start after skip;
- in-flight tools complete quickly with a neutral result;
- local and realtime paths use the same semantics;
- this is not a fatal user-facing error.

The wire event is conversation-scoped:

- `conversation.tools.skip`

This intentionally replaces request-scoped cancel as the primary product model for “skip tools”.

## Device-Only Tools

Some tools are valid only on the device that owns the user context. The initial examples are:

- `current_date_time`
- `nearby_places`

These are marked with `is_device_only`.

Rules:

- in local flow, device-only tools behave normally;
- in realtime flow, the host must not inject its own server-local copy of a device-only tool for a remote client request;
- device-only is enforced in metadata and routing, not by adding fallback behavior inside the tool implementation.

## Provider Capability Policy

Provider support for tools is not equally discoverable across providers. We do not pretend to have precise runtime knowledge where the provider does not expose a reliable capability flag.

Current policy:

- trust machine-readable metadata when the provider exposes it clearly;
- keep `unknown` separate from `unsupported`;
- do not invent a fake runtime certainty just because tool use is documented generally.

Research note:

- [docs/research/tools.md](/Users/super/git/valdis-swift/docs/research/tools.md)

## Current Owners

These are the intended owners in the current architecture:

- `ClientToolRegistry`
  runtime registry of client-owned tools
- `ClientToolDefinitionCatalog`
  builds advertised definitions and effective snapshots
- `ClientToolsSessionCoordinator`
  client-side lifecycle owner for advertised snapshot and inbound distributed execution
- `ClientToolExecutionBroker`
  host-side distributed execution broker
- `HttpLlmCapability` / `HttpLlmToolDelegate`
  `.http` `AnyLanguageModel` tool loop calling `ConversationToolExecution` / `ToolExecutorClient`
- `InferenceRunner`
  `.apple` / legacy runner step, tool loop, append-back, continuation
- concrete tools
  business logic only

These are explicitly not tool-lifecycle owners:

- realtime routing types by themselves;
- provider capability adapters;
- conversation entry points such as message facets.

Those layers may call into the tool architecture, but they should not absorb tool policy ownership.

## Updating This Document

- When tool ownership changes, update this file first rather than scattering rationale across task checklists.
- When a new tool introduces a new cross-cutting rule, add the rule here and keep tool-specific business details in the task note or implementation.
- If the final model diverges materially from the task history, preserve the current architecture here and leave the old task files as historical rollout records.
