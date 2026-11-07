# mcp-tool-execution Specification

## Purpose
Defines how tools discovered from enabled MCP sources are named, offered to the model and to connected clients, and executed through operation-scoped `tools/call` sessions with explicit `AppError` outcomes.

## Requirements

### Requirement: Enabled ready sources contribute advertised tools
The local runtime SHALL advertise to the model every tool discovered by an enabled source in `ready` state, using the model tool name `<serverName>__<toolName>`, the tool's description, and its input schema. Sources in any other state SHALL contribute no tools. MCP tools SHALL be merged after client tools and local tools.

#### Scenario: Ready source contributes tools
- **WHEN** an enabled source is `ready` with tools `search` and `fetch` and its `serverName` is `docs`
- **THEN** the model receives tools named `docs__search` and `docs__fetch` with their MCP descriptions and input schemas

#### Scenario: Source is not ready
- **WHEN** a source is `disabled`, `loading`, `notAuthorized`, or `failed`
- **THEN** none of its tools are advertised

#### Scenario: Source state changes between messages
- **WHEN** a source becomes `ready`, disabled, or removed between two messages
- **THEN** the next message is sent with a tool catalog that reflects the new source state

### Requirement: Advertised MCP tool names are valid and unique
An advertised MCP tool name SHALL match `^[A-Za-z0-9_-]{1,64}$` and SHALL NOT equal the name of a client tool, a local tool, or another advertised MCP tool. A discovered tool that violates either rule SHALL NOT be advertised and SHALL be reported as unavailable in its source row.

#### Scenario: Name is too long or has invalid characters
- **WHEN** `<serverName>__<toolName>` is longer than 64 characters or contains a character outside `A-Z`, `a-z`, `0-9`, `_`, `-`
- **THEN** that tool is not advertised
- **AND** its source row marks it unavailable because of an invalid name

#### Scenario: Name conflicts
- **WHEN** `<serverName>__<toolName>` equals the name of another advertised tool
- **THEN** the MCP tool is not advertised
- **AND** its source row marks it unavailable because of a name conflict

### Requirement: MCP tool calls use operation-scoped sessions
A call to an advertised MCP tool SHALL open a new session to the tool's source, initialize it, send one `tools/call` with the original MCP tool name and the model-provided arguments, and close the session when the call completes, fails, or is cancelled. The call SHALL use the source's authorization context non-interactively and SHALL NOT open a browser.

#### Scenario: Successful call
- **WHEN** the model calls `docs__search` with arguments `{"query": "x"}`
- **THEN** the runtime sends `tools/call` named `search` with those arguments to source `docs`
- **AND** the session is closed after the response

#### Scenario: Call is cancelled
- **WHEN** the response is cancelled while an MCP tool call is in flight
- **THEN** the call's session and transport are cleaned up

#### Scenario: Source is disabled or removed before the call
- **WHEN** the model calls an MCP tool whose source is no longer enabled and ready
- **THEN** the call fails with an `AppError` naming the source and tool
- **AND** no session is opened

### Requirement: MCP tool results map to tool outcomes
A successful `tools/call` response SHALL become the tool output returned to the model. Text content SHALL be passed as text; non-text content SHALL be represented by its content type and MIME type without binary payloads. A response with `isError` set to `true` SHALL become a recoverable tool outcome whose output contains the returned content.

#### Scenario: Text result
- **WHEN** `tools/call` returns text content
- **THEN** the model receives that text as the tool output

#### Scenario: Tool reports an error result
- **WHEN** `tools/call` returns content with `isError: true`
- **THEN** the tool outcome is recoverable with an `AppError` naming the source and tool
- **AND** the model receives the returned content as the tool output

#### Scenario: Non-text content
- **WHEN** `tools/call` returns image, audio, or embedded resource content
- **THEN** the tool output describes each item by type and MIME type without its binary data

### Requirement: MCP tool call failures are explicit
A tool call that cannot complete SHALL fail with an `AppError` that identifies the source and tool and SHALL NOT be retried or substituted automatically. A call rejected because authorization is required SHALL set its source state to `notAuthorized`.

#### Scenario: Authorization is required during a call
- **WHEN** the server rejects a tool call because user authorization is required
- **THEN** the call fails with an authorization-required `AppError`
- **AND** the source state becomes `notAuthorized` and its tools are no longer advertised

#### Scenario: Server is unreachable or the protocol fails
- **WHEN** session initialization or `tools/call` fails for a transport or protocol reason
- **THEN** the call fails with an `AppError` carrying the source and tool in its details
- **AND** the source state is not changed by that failure

### Requirement: Host MCP tools are available to connected clients
When a server runtime serves a connected client that enabled server tools, the server SHALL include its advertised MCP tools in that client's tool catalog after the client's tools and the server's local tools, and SHALL execute those calls on the server. A client that did not enable server tools SHALL NOT receive the server's MCP tools.

#### Scenario: Client enables server tools
- **WHEN** a connected client sends a message with server tools enabled
- **THEN** the server's advertised MCP tools are part of that message's tool catalog
- **AND** calls to those tools execute on the server through its MCP sources

#### Scenario: Client does not enable server tools
- **WHEN** a connected client sends a message with server tools disabled
- **THEN** no server MCP tools are included in that message's tool catalog

#### Scenario: Client tool has the same name
- **WHEN** a client tool has the same name as a server MCP tool
- **THEN** the client tool is kept and the server MCP tool is omitted from that message's catalog
