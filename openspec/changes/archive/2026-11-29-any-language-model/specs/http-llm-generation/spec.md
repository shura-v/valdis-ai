# HTTP LLM Generation — Spec Delta

## Purpose

Определяет пользовательское HTTP LLM-подключение по API type: настройку и сохранение новых подключений в V6, удаление старых HTTP LLM-подключений при обновлении с V5, стандартный список моделей и non-streaming генерацию с контекстом приложения и внешним исполнением инструментов.

## ADDED Requirements

### Requirement: Integration follows the unmodified SDK's documented contracts
The integration SHALL treat the unmodified SDK's documented public contracts as authoritative. Before SDK decisions, implementation or blocker reports, consult version-matched documentation and examples in `/Users/super/git/AnyLanguageModel` and record evidence in design. Library patches SHALL NOT be used.

#### Scenario: Select an SDK API
- **WHEN** an integration decision concerns generation, tool execution, continuation or content decoding
- **THEN** the relevant SDK documentation and examples are checked against the pinned version before implementation
- **AND** design identifies the version, source paths/examples and documented behavior supporting that decision

#### Scenario: An application assumption differs from documented SDK behavior
- **WHEN** a local fixture or proposed adapter expects behavior different from the SDK's documented contract
- **THEN** the developer first re-examines the application integration and API selection without modifying the SDK
- **AND** any unresolved application requirement is raised for agreement rather than silently weakened or treated as authorization for a library patch

#### Scenario: A legacy tool schema differs from the SDK representation
- **WHEN** Valdis advertises a tool to AnyLanguageModel
- **THEN** it registers the tool through `LanguageModelSession` using the SDK's `Tool` and `GenerationSchema` APIs; the SDK encodes the provider request
- **AND** it SHALL NOT inject `tools` through `extraBody` or rewrite the HTTP body to reproduce a legacy representation
- **AND** if the SDK cannot express a required schema constraint, the mismatch SHALL be raised explicitly rather than silently dropping the constraint

#### Scenario: A library modification is proposed
- **WHEN** a proposal would change SDK source or manifests, use a patched fork/vendor copy or apply a build-time dependency patch
- **THEN** it is rejected, including after documentation review; the library remains unmodified

### Requirement: HTTP connections are configured by API type
The application SHALL configure HTTP LLM connections with optional `Alias`, optional secure `API Key`, required `API Type` and required `Base URL`. API Type SHALL offer `completions`, `responses` and `anthropic`, without a server-brand selector or automatic brand detection. Base URL SHALL be an absolute HTTP or HTTPS address with a host.

#### Scenario: Add a local connection
- **WHEN** the user saves a valid Base URL and API Type with an empty alias and key
- **THEN** the connection is saved without a placeholder credential or invented alias
- **AND** the same API choices are available on supported client platforms

#### Scenario: Invalid required input
- **WHEN** the user attempts to save a missing API Type or an empty, malformed or non-HTTP Base URL
- **THEN** the editor shows an actionable validation error and does not save the invalid connection

### Requirement: Connections have one list and a modal editor
The HTTP connection list SHALL display each connection's alias, when present, and Base URL, with edit and delete controls on the right. Editing SHALL use a modal window. Saving SHALL retain connection identity; cancelling SHALL leave persisted fields and credentials unchanged. Alias SHALL remain optional during editing.

#### Scenario: Edit an existing connection
- **WHEN** the user saves an alias or endpoint change in the modal editor
- **THEN** the same connection is updated and the list reflects its new values
- **AND** leaving the existing credential unchanged preserves its Keychain value

#### Scenario: Cancel edits
- **WHEN** the user changes fields or credential input and cancels the modal
- **THEN** the original connection and credential remain unchanged

### Requirement: Connection deletion is isolated
When a user deletes a V6 HTTP connection in the editor, the application SHALL remove only that connection, its associated credential and its selection references. It SHALL preserve other connections and conversation history and SHALL NOT automatically select a replacement connection or model.

#### Scenario: Delete the selected HTTP connection
- **WHEN** the user confirms deletion of the selected HTTP connection
- **THEN** that connection and its associated selection and credential are removed
- **AND** other connections, their credentials and conversation history remain unchanged
- **AND** setup explicitly requires a new selection

### Requirement: Requests follow the selected API and Base URL
Requests SHALL preserve the configured Base URL path prefix and selected model identifier. Completions SHALL append `chat/completions`, Responses `responses`, and Anthropic `v1/messages`. The editor SHALL explain these protocol-specific URL conventions; the runtime SHALL NOT choose an API or URL from a brand name.

#### Scenario: Prefixed endpoints
- **WHEN** completions or responses uses `https://example.test/proxy/v1` and anthropic uses `https://example.test/proxy`
- **THEN** the respective paths are `/proxy/v1/chat/completions`, `/proxy/v1/responses` and `/proxy/v1/messages`
- **AND** trailing slashes do not duplicate separators or version segments

### Requirement: Generation receives complete non-streaming responses
Local chat and WebSocket-originated chat SHALL use the same host-side HTTP generation path without `InferenceRunner`. One SDK `respond` SHALL drive the entire turn, including separate non-streaming HTTP requests for tool rounds. Each request SHALL process one complete JSON response without SSE or token streaming. Realtime commands and events SHALL remain wire-compatible, including the full conversation DTO in Stop updates. Apple/on-device generation SHALL keep its existing runner path.

#### Scenario: Realtime chat needs a client tool
- **WHEN** the host receives a chat request over WebSocket and its HTTP provider requests a tool on the connected client
- **THEN** Valdis delivers the call to that client and returns its actual result to the same SDK turn
- **AND** the SDK continues on the host and the client receives the chat events and one final answer, without initiating another inference turn

#### Scenario: Complete response
- **WHEN** the endpoint returns a valid full response
- **THEN** the application processes its answer and tool calls after receiving that response
- **AND** generation has not requested SSE or published token-by-token model output

#### Scenario: Incompatible streaming response
- **WHEN** the endpoint returns SSE despite a non-streaming request
- **THEN** the application reports an explicit protocol error instead of switching to a streaming parser

### Requirement: API keys are optional and remain secret
HTTP requests SHALL omit authentication headers when no API key is configured and use the selected protocol's authentication mechanism when one is supplied. Credentials SHALL remain in secure storage and SHALL NOT appear in connection rows or logs. Failure to read a configured credential SHALL be an error rather than anonymous access.

#### Scenario: Local endpoint without authentication
- **WHEN** generation or model listing uses a connection without an API key
- **THEN** the request contains neither an empty bearer token nor an empty API-key header
- **AND** no dummy credential is substituted

#### Scenario: Credential access or authorization fails
- **WHEN** a configured credential cannot be read or an endpoint returns HTTP 401 or 403
- **THEN** the operation reports an actionable error without retrying anonymously or changing endpoints

#### Scenario: Explicit credential removal
- **WHEN** the user explicitly removes the API key and saves the editor
- **THEN** subsequent requests omit authentication and the removed secret is no longer retained for that connection

### Requirement: Model discovery uses the selected protocol
Model discovery SHALL use `models` relative to Base URL for completions/responses and `v1/models` for anthropic, with the protocol's response format and pagination. It SHALL retain returned model IDs, avoid brand-based filters or priorities, and report unsupported or invalid listing explicitly instead of using native server endpoints or hardcoded models.

#### Scenario: Standard model list
- **WHEN** a compatible endpoint returns its standard model list
- **THEN** those models are available for selection without owner-name filtering, preferred brand models or vendor-specific discovery requests

#### Scenario: Listing is unavailable
- **WHEN** the standard model endpoint returns an unsupported-path error or invalid response
- **THEN** setup reports that listing failed and preserves the existing stored selection
- **AND** it does not call a native server endpoint, invent a default model or silently choose another one

### Requirement: Unknown model capabilities remain unknown
The application SHALL represent image/tool support as unknown when the chosen protocol supplies no applicable information. It SHALL NOT derive support from server brands, hostnames, model-name heuristics or proprietary discovery endpoints, and SHALL NOT present unknown support as confirmed support or confirmed lack of support.

#### Scenario: Listing contains only model identifiers
- **WHEN** the model list contains no applicable image/tool capability metadata
- **THEN** those capabilities remain unknown and no vendor-specific metadata request is sent

### Requirement: Runtime behavior is independent of server brand
HTTP LLM runtime behavior SHALL depend on API Type and explicit configuration rather than brand. It SHALL use no native model-management calls, server-specific response repair, brand headers, brand timeout exceptions or automatic brand presets. The application SHALL surface protocol failures instead of fabricating successful assistant messages.

#### Scenario: Previously recognized server
- **WHEN** a compatible endpoint identifies itself as LM Studio, Ollama, OpenRouter, oMLX or another server
- **THEN** requests still follow the selected protocol without additional vendor probes, parsing repairs or special routing

#### Scenario: Fresh installation
- **WHEN** setup opens with no configured HTTP connections
- **THEN** the HTTP list is empty and offers connection creation without seeding brand presets

### Requirement: Request extensions preserve explicit generation options
The runtime SHALL support additional JSON generation options outside the standard schema, preserving names, nesting and types. Explicit options SHALL override corresponding generation defaults. Extensions SHALL NOT enable streaming or replace the selected model, prepared context or application tool definitions; conflicting input SHALL fail explicitly.

#### Scenario: Local server accepts additional parameters
- **WHEN** generation supplies `{"chat_template_kwargs":{"enable_thinking":true},"top_k":40}` as body extensions
- **THEN** the outgoing body contains those keys and values without brand filtering

#### Scenario: An extension enables streaming
- **WHEN** an extension requests `stream: true`
- **THEN** generation rejects the conflicting configuration before sending an HTTP request

### Requirement: Reasoning is distinct from the final answer
The runtime SHALL send explicitly configured reasoning/thinking options in the selected protocol's format and keep reasoning separate from the final answer. A reasoning-only response without tool calls SHALL fail explicitly. Rejected options SHALL NOT be silently removed or downgraded.

#### Scenario: Reasoning followed by an answer
- **WHEN** a compatible endpoint returns both reasoning and final answer content
- **THEN** the completed assistant message contains only the final answer content

#### Scenario: Reasoning without an answer
- **WHEN** a response contains reasoning but neither final answer content nor tool calls
- **THEN** the runtime reports that thinking produced no final answer

#### Scenario: Reasoning option is rejected
- **WHEN** the endpoint rejects an explicitly configured thinking parameter
- **THEN** generation reports the error without retrying with a different effort level

### Requirement: Application context determines every new response
Every new response SHALL use the application's prepared instructions, history, summary, trailing user content and selected attachments. A transport library's previous conversation state SHALL NOT replace this context or be persisted as a second conversation history.

#### Scenario: History is edited between messages
- **WHEN** the application removes an earlier message before preparing the next response
- **THEN** the next request contains the updated context without a stale copy of the removed message

#### Scenario: Images are selected for context
- **WHEN** the context includes historical images and an image in the current user message
- **THEN** the request preserves their message association and includes each selected image once

### Requirement: The application owns tool execution
Generation SHALL return tool calls with their original identifiers, names and JSON arguments to the application's tool executor. Valdis SHALL execute local, client and MCP tools under its existing policies. The SDK SHALL continue the turn only when Valdis supplies the actual results via `.provideOutput`; it SHALL NOT invoke the tools a second time. On completion, the application SHALL persist one assistant message with the full answer, including any assistant text from tool rounds exactly once.

#### Scenario: Multiple tools follow assistant text
- **WHEN** a full response contains leading text followed by two tool calls
- **THEN** the application receives both calls in their original order
- **AND** each call executes once in the application; the SDK sends no continuation request until both results are available

#### Scenario: Two tool calls share an identifier in one response
- **WHEN** two tool calls in the same response have the same provider call ID
- **THEN** Valdis reports an `AppError` before executing either call and sends no continuation request
- **AND** for Responses the identifier of a `function_call` is its `call_id`, independent of its output item `id`

#### Scenario: Tool arguments are invalid
- **WHEN** a complete response contains malformed or truncated tool arguments, even if the SDK could repair them
- **THEN** Valdis reports an `AppError` before executing any tool from that response and no continuation request is sent

### Requirement: Tool continuation preserves round context
Continuation SHALL send previous calls and real application outputs exactly once, preserving identifiers, leading text and protocol-required reasoning metadata. It SHALL add no synthetic user message or fabricated tool output. Continuation state SHALL belong only to the active response and endpoint.

#### Scenario: Two tool rounds complete one response
- **WHEN** the application supplies results for two successive tool rounds
- **THEN** each continuation contains its preceding calls and outputs once
- **AND** one completed assistant message is persisted after the final answer

#### Scenario: Reasoning requires replay metadata
- **WHEN** the endpoint returns signed thinking or reasoning items needed for continuation with a tool call
- **THEN** the next non-streaming request retains those data and their round association without displaying them as the final answer

#### Scenario: A tool result is missing
- **WHEN** continuation lacks an output for a pending call
- **THEN** it fails before sending a request and does not invent a tool result

### Requirement: Failures and cancellation are explicit
Transport, HTTP and decoding failures SHALL use the application's error contract. Cancellation SHALL stop active work, release response-scoped state and prevent continuation. Invalid or incomplete JSON and empty answers without calls SHALL NOT produce successful completion, automatic API substitution or SDK fallback.

#### Scenario: Invalid full response
- **WHEN** an endpoint returns truncated JSON, an error envelope or a response missing required result data
- **THEN** the application receives an explicit failure rather than a fabricated assistant message

#### Scenario: Fatal tool failure versus recoverable result
- **WHEN** the first of two calls fails fatally under the application's tool policy
- **THEN** Valdis reports failure, does not start the second tool and sends no continuation or successful terminal event
- **AND** a recoverable tool error, when the policy defines it as an output, is returned to the model under the original call ID instead

### Requirement: HTTP turn lifecycle
The same host-side rules SHALL apply to local and WebSocket requests. The conversation SHALL decide whether to admit a turn, when to read its history and whether its final answer may be published. These decisions belong to the conversation across provider changes. The registry SHALL own connection selection and phase; each `LlmSession` SHALL own the work bound to its connection. The SDK session drives generation and tool rounds for one admitted turn.

#### Scenario: Stop while an admitted turn is waiting for its session
- **WHEN** the conversation receives Stop before turn A obtains its session
- **THEN** a later session or acquisition error for A produces no generation request, assistant message or conversation error
- **AND** a new turn admitted after Stop can proceed independently of A

#### Scenario: Stop arrives after a rename
- **WHEN** a client has applied a rename and then receives an older Stop `conversation.updated` with `payload.state_only: true`
- **THEN** it applies the state and error fields without replacing the title or other metadata
- **AND** an update without the flag, or with `false`, retains full-import behavior

#### Scenario: A replacement obtains its session before the earlier turn
- **WHEN** turn A is waiting for its session and the conversation accepts replacement B
- **THEN** a late session or acquisition error for A cannot send a generation request, cancel B or publish an error for B

#### Scenario: Stop or replace a turn before publication starts
- **WHEN** Stop cancels turn A, or turn B replaces A, during preparation, generation or a tool wait
- **THEN** A releases its work without saving a final answer, starting another tool or sending another HTTP request
- **AND** a late result for A cannot publish an event or change the state of B

#### Scenario: A new turn arrives during final publication
- **WHEN** the conversation has accepted A's final answer for publication and B arrives, even before the first storage write for A
- **THEN** A's successful publication saves one answer, emits one creation event and finishes its terminal state update before B enters `streaming`
- **AND** B reads the committed history after publication; its outgoing prompt reflects A's saved answer under the normal context policy

#### Scenario: Submit an edit without a model for the new answer
- **WHEN** the user submits an edit and the client is responsible for selecting the model but has none
- **THEN** the editor retains the text and attachments, reports the missing selection and does not submit a change to history
- **AND** when model selection is delegated to the server, the server MUST resolve its selection before updating the question or marking later messages deleted
- **AND** an edit without a response request does not require a model; a generation failure after a committed edit leaves the corrected question in history

#### Scenario: Edit a question while its answer is being published
- **WHEN** the user edits a question after its original answer was accepted for publication but before it was saved
- **THEN** the edit waits for that conversation's publication before updating the question and marking later messages deleted
- **AND** the next prompt contains the edited question and excludes the answer to the original text

#### Scenario: Delete a conversation with active or waiting turns
- **WHEN** deletion of a conversation starts
- **THEN** that conversation closes admission before waiting for any turn or publication; queued turns and running turns that have not started publication are cancelled
- **AND** deletion waits for any already accepted publication to finish before removing the messages
- **AND** a turn arriving during deletion is rejected, even if it uses a newly connected provider; it is not queued for later and sends no generation request or assistant message

#### Scenario: Switch connections while a turn is in flight
- **WHEN** the user changes provider, including editing the new provider's settings while the old connection is closing
- **THEN** the retiring session accepts no new work, cancels unfinished generation and waits for its work, including accepted publication, to finish before the registry connects the latest selection
- **AND** a late tool result from the retired connection cannot continue a turn on either connection

#### Scenario: Reconnect overlaps an ordinary connection check
- **WHEN** recovery requests a reconnect for a persistent LLM connection while an ordinary check for the same selection is already running
- **THEN** after the check, the registry uses the current selection and phase: it reconnects the still-selected provider if recovery is still needed, and leaves an already recovered connection in place

### Requirement: Upgrading removes legacy HTTP LLM connections
The V5 → V6 upgrade SHALL delete LLM connections of kind `ollama`, `openAICompatible` or `anthropic`, their active selections and model drafts, and their last-connection hints. It SHALL NOT look up, validate or convert their URLs, API types, credentials, models or settings, or access Keychain. It SHALL NOT create or select a replacement provider or model.

#### Scenario: The selected legacy connection is removed
- **WHEN** a V5 store contains all three legacy LLM kinds and one of them is selected
- **THEN** none of the three connections, their model selections, drafts or brand hints remain in V6, and the former selection is empty
- **AND** the user can explicitly create and select a new V6 HTTP connection using the normal editor

#### Scenario: Legacy configuration cannot be resolved
- **WHEN** a legacy HTTP LLM connection has an empty or malformed URL, unknown settings or an unavailable credential
- **THEN** it is removed just like a fully configured connection; none of those fields blocks the upgrade
- **AND** the upgrade makes no endpoint request and does not read, write or delete any Keychain item

### Requirement: Upgrade preserves unrelated data and does not repeat cleanup
The upgrade SHALL preserve all other providers, their settings, selections and hints, and all conversations, message history and attachments. A migration failure SHALL NOT reset the store. Reopening V6 SHALL leave connections and selections unchanged, including HTTP connections created in V6.

#### Scenario: A surviving provider is already selected
- **WHEN** a V5 store contains legacy HTTP LLM connections alongside selected Apple/on-device, client/server or STT/TTS providers
- **THEN** the surviving providers keep their IDs, settings, credential references, model or voice selections and hints
- **AND** conversations, messages and their attachments remain available, including chats that used a removed connection

#### Scenario: Reopen after creating a V6 HTTP connection
- **WHEN** the user creates and selects an HTTP connection after upgrading and reopens V6
- **THEN** the new connection and selection persist, including when its API Type is `anthropic`
- **AND** no removed connection, selection or hint is recreated
