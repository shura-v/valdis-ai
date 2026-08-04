## Purpose

Defines a small MCP boundary in which every configured entry independently supplies a list of tool definitions and an explicit source status.

## ADDED Requirements

### Requirement: Config entries define tool sources
The system SHALL represent every valid entry in `mcp.json` as one MCP tool source identified by the entry's stable `serverName`.

#### Scenario: Mixed local and remote entries
- **WHEN** a valid config contains local stdio and remote Streamable HTTP entries
- **THEN** the source list contains one independently identifiable source for every entry

#### Scenario: Entry removed from config
- **WHEN** Reload reads a config from which an entry has been removed
- **THEN** the resulting source list no longer contains that source

### Requirement: Reload produces fresh source results
The system SHALL reread and validate `mcp.json` on every Reload and SHALL inspect every valid source without reusing a previous inspection result as a substitute for the new operation.

#### Scenario: Unchanged config is reloaded
- **WHEN** the user reloads a valid config whose contents have not changed
- **THEN** every configured source performs a new inspection and publishes the result of that inspection

#### Scenario: Config validation fails
- **WHEN** Reload encounters malformed JSON or an invalid source definition
- **THEN** Reload reports the config error before starting source inspection

### Requirement: Source state describes the tool-list outcome
Each source row SHALL expose exactly one state: `loading`, `notAuthorized`, `authorized(tools)`, or `failed(AppError)`. A source SHALL become `notAuthorized` only from explicit authorization state and SHALL NOT infer authorization from an unrelated transport or protocol error.

#### Scenario: Source returns tools
- **WHEN** source initialization and `tools/list` succeed
- **THEN** the source state is `authorized` and contains the complete discovered tool list

#### Scenario: Interactive authorization is required
- **WHEN** a remote source cannot be inspected without user authorization
- **THEN** its state is `notAuthorized` and background inspection does not open a browser

#### Scenario: Non-authorization failure
- **WHEN** a source cannot initialize or list tools for a reason other than required user authorization
- **THEN** its state is `failed` with an `AppError` and is not reclassified as `notAuthorized`

### Requirement: Sources operate independently
An operation for one source SHALL NOT block another source from publishing its own result, and a failure for one source SHALL NOT replace or invalidate another source's result.

#### Scenario: One source stalls
- **WHEN** one source remains in `loading` while another completes inspection
- **THEN** the completed source publishes its result without waiting for the stalled source

#### Scenario: One source fails
- **WHEN** one source fails while another returns tools
- **THEN** the source list contains the failed state for the first source and the authorized tool list for the second source

### Requirement: Authorization is source-scoped and explicit
Sign-in and sign-out SHALL target one named source, and authorization work for that source SHALL NOT mutate any other source.

#### Scenario: User signs in
- **WHEN** the user starts Sign in for a source in `notAuthorized`
- **THEN** only that source runs interactive authorization and republishes its inspection result after authorization completes

#### Scenario: User signs out
- **WHEN** the user signs out of an authorized source
- **THEN** only that source clears its in-memory authorization state and becomes `notAuthorized`

#### Scenario: Authorization-relevant source definition changes
- **WHEN** Reload changes or removes a source definition associated with in-memory authorization data
- **THEN** the previous authorization data is removed and is not applied to the changed or removed source

### Requirement: Source management hides connection lifecycle
The source-management contract SHALL expose config loading, per-source tool listing, source-scoped authorization, and source results without exposing keep-alive, restart, backoff, transport, process, or protocol-session controls.

#### Scenario: Consumer lists MCP sources
- **WHEN** setup UI or tool-catalog integration requests MCP source information
- **THEN** it receives source identities, states, and tool definitions without managing connections or processes

#### Scenario: Source operation finishes or is cancelled
- **WHEN** source inspection or authorization finishes, fails, or is cancelled
- **THEN** resources created for that operation are cleaned up without a consumer-issued lifecycle command
