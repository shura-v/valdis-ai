# HTTP LLM Generation — Spec Delta

## Purpose

Определяет пользовательское HTTP LLM-подключение по API type: настройку, сохранение существующих подключений, стандартный список моделей и non-streaming генерацию с контекстом приложения и внешним исполнением инструментов.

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
Deleting a connection SHALL remove only that connection, its associated credential and its selection references. It SHALL preserve other connections and conversation history and SHALL NOT automatically select a replacement connection or model.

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
Each generation step SHALL request and process one complete JSON response without SSE, token streaming or a streaming workaround. Tool continuation SHALL be a separate non-streaming request after application tool results arrive. Internal application events SHALL NOT cause partial model output to be treated as a completed response.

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
Generation SHALL return tool calls with their original identifiers, names and JSON arguments to the application's tool executor. The generation library SHALL NOT execute client, local or MCP tools or request the next round before application tool results are supplied. Leading assistant text SHALL be retained.

#### Scenario: Multiple tools follow assistant text
- **WHEN** a full response contains leading text followed by two tool calls
- **THEN** the text and both calls are delivered in their original order
- **AND** the library performs no tool side effect or continuation request

#### Scenario: Tool arguments are invalid
- **WHEN** a model returns invalid tool arguments
- **THEN** generation fails explicitly without executing the tool using substituted empty arguments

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

#### Scenario: Cancel before tool continuation
- **WHEN** a response is cancelled while waiting for a tool result
- **THEN** no continuation request or completed assistant message is produced and response-scoped state is released

### Requirement: Existing HTTP connections migrate without losing identity
Migration SHALL map existing Anthropic connections to `anthropic` and other HTTP LLM connections to `completions`. It SHALL preserve IDs, aliases, credential references and values, selected connections/models, model parameters and conversation data. URL conversion SHALL retain the previous effective endpoint's host and prefix while adapting its protocol path.

#### Scenario: Migrate mixed HTTP connections
- **WHEN** existing Anthropic, OpenAI-compatible and native Ollama connections are migrated
- **THEN** they remain addressable by the same IDs with their original aliases, credentials and model selections
- **AND** their API types become anthropic, completions and completions respectively
- **AND** Ollama uses the compatible API base rather than the removed native API

#### Scenario: Old connection used an implicit URL
- **WHEN** a connection previously relied on a known built-in URL rather than a stored address
- **THEN** migration materializes that previous effective address using the new protocol convention
- **AND** the new runtime no longer supplies brand-based URL defaults

#### Scenario: Preserved model is unavailable after conversion
- **WHEN** the migrated endpoint rejects the preserved model identifier
- **THEN** the application reports the failure without silently replacing the model or deleting its selection

### Requirement: Migration removes only obsolete HTTP metadata
Migration SHALL remove obsolete HTTP brand discriminators, discovery metadata and brand-scoped selection hints after preserving active references. It SHALL leave non-HTTP providers and unrelated secrets/data unchanged. Reopening the store SHALL NOT repeat conversion, duplicate connections or reset selections; migration failure SHALL NOT trigger a store reset.

#### Scenario: Reopen a migrated store
- **WHEN** migration has completed and the application opens the store again
- **THEN** connection counts, IDs, credentials and selected models remain unchanged
- **AND** obsolete HTTP brand metadata does not reappear

#### Scenario: Non-HTTP settings coexist
- **WHEN** migration processes a store containing Apple/on-device, client/server and STT/TTS settings
- **THEN** those settings, their credentials and their selections retain their previous values
