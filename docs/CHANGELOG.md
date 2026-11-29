## 2026-11-30 00:03 – Chat UI polish and smoother scrolling (v2.1.0)
- Bumped app version to `2.1.0` (`20261130.1`) and updated `docs/whats-new.md` and `docs/app-store-connect/app-review-notes.md`.
- Migrated chat Markdown rendering from `Textual` to `Lakr233/MarkdownView` (`4.8.7`) with native streaming support (`MarkdownStreamView`), syntax-highlighted code blocks, and content-hugging width for user message bubbles (`MarkdownText`).
- Switched `ChatConversationView` from `List` to `ScrollView` + `LazyVStack` and optimized scroll metrics observation (`ScrollMetrics` without per-pixel `contentOffsetY`/`contentHeight` state churn and local macOS width measurement) for smooth, jitter-free chat scrolling.
- Replaced user message expand/collapse truncation with a `200 pt` vertically scrollable Markdown container while keeping outer bubble controls unchanged.
- Polished chat UI: circular message toolbar buttons with comfortable padding, always-visible assistant message actions on macOS, refined message spacing and macOS bottom scroll padding (`8 pt`), updated macOS chat typography to `15 pt`, and credited `MarkdownView` in `AboutView`.

## 2026-11-29 16:07 – Prepare v2.0.0 release on AnyLanguageModel 1.4.1
- Bumped app version to `2.0.0` (`20261129.1`) and updated `docs/whats-new.md` with v2.0.0 release notes.
- Upgraded pinned `AnyLanguageModel` from `1.3.0` to `1.4.1` (`ad3c5a1d1e9a36e4c55d80b9244650b60ab03c17`, keeping the `AsyncHTTPClient` trait) to pick up the upstream Anthropic top-level `system` fix (`#431` / PR `#433`), deterministic OpenAI JSON key sorting (`#432`), and empty-key / empty-signature fixes (`#417`, `#425`), and added `testAnthropicSendsInstructionsInTopLevelSystemWithoutDuplicatingUserMessage` in `HttpLlmCapabilityTests`.
- Switched HTTP LLM generation and model discovery to a single `ProviderKind.http` provider (`HttpLlmCapability`) supporting `completions`, `responses`, and `anthropic` with explicit Base URLs, optional API keys, typed JSON extensions, and non-streaming full JSON responses (no SSE/token streaming).
- Replaced branded HTTP LLM providers (`ollama`, `openAICompatible`, `anthropic`) and native server-specific model management/probes/headers/repairs/presets with a unified HTTP connections list (`square.and.pencil` edit action) and modal editor (`HttpConnectionsFeature` / `HttpConnectionEditorFeature`), and removed unused `MacPaw/OpenAI` and `SwiftAnthropic` packages.
- Activated SwiftData schema V6 with custom V5 → V6 cleanup that removes legacy HTTP LLM connections and their selections/drafts/hints without touching Keychain, non-HTTP providers, conversations, messages, or attachments; users create and select new HTTP connections manually.
- Routed local and WebSocket HTTP turns through `LocalMessageFacet.runHttpTurn` → `LlmSession` → one SDK `respond` turn with Valdis-owned tool execution and pre-SDK tool-argument validation; Apple Foundation Models remains on `InferenceRunner`.
- Removed the unsupported-language warning for Apple Foundation Models in LLM setup and setup health checks (`LLMSelectionFeature`, `ProviderSettingsSetupView`, `SetupAggregator`), and fixed the macOS LLM setup segmented tab switcher collapsing horizontally when `providerConfigured` transitions from `false` to `true`.
- Synced `openspec/specs/http-llm-generation/spec.md`, archived `openspec/changes/archive/2026-11-29-any-language-model`, moved `docs/tasks/done/any-language-model-http-turn.md`, and updated `docs/inference.md` and `docs/architecture/inference.md`.

## 2026-11-16 13:05 – Require documentation-first SDK integration
- Treat the unmodified AnyLanguageModel public API as the source of truth; consult documentation and examples in the user's local clone, verify them against the pinned version and record evidence before integration decisions.
- Align all four OpenSpec artifacts with the unconditional dependency patch ban; mark the earlier respond/stop approach as an unaccepted hypothesis and require documentation review before gate 1.4.

## 2026-11-16 11:53 – Restore unmodified dependencies and reopen the SDK gate
- Reverted the local AnyLanguageModel source changes, verified clean upstream 1.3.0 and removed both stored dependency patch files and reapplication instructions.
- Prohibit dependency patches in AGENTS.md and reopen gate 1.4: earlier passing results used a modified SDK. Preserve application work and reproducer tests; investigate the public API integration before continuing.
- No builds or tests were run after rollback; runtime, schema, UI and user data remain unchanged.

## 2026-11-16 01:22 – Reproduce malformed tool-argument repair in the SDK
- Added two full-response fixtures showing that Chat Completions and Responses silently complete truncated tool arguments instead of returning an error.
- Fifteen existing tests pass and both new fixtures fail without suppression. Transcript integration remains blocked pending a separately approved strict-decoding SDK patch.

## 2026-11-16 01:14 – Add non-streaming HTTP generation and optional authentication
- Added full-response generation for all three API types, a common 600-second transport timeout and optional API-specific authentication without anonymous retries.
- Preserve typed JSON/thinking extensions while rejecting overrides of managed request fields; fifteen focused Xcode tests pass, including credential, protocol and malformed-response cases.

## 2026-11-16 00:58 – Prepare API-based HTTP runtime configuration
- Added explicit completions, responses, and anthropic API types with mandatory HTTP(S) Base URL and API-only SDK model selection.
- Prepared the common HTTP provider kind without factory/schema cutover or new presets; all nine focused Xcode tests pass.

## 2026-11-16 00:49 – Pass the non-streaming SDK compatibility gate
- Saved the approved AnyLanguageModel 1.3.0 patch for stopped-round leading text and lossless Responses reasoning replay; verified clean-source patch application.
- All five unchanged public-API contract tests pass through Xcode. Runtime cutover remains ahead; durable delivery of the patched dependency is required before final acceptance.

## 2026-11-16 00:25 – Verify external tool-result continuation contracts
- Added public-API Responses reasoning replay and Anthropic signed-thinking replay fixtures with two real tool outputs and no new user prompt.
- Anthropic continuation passes; Responses drops the required reasoning item. The full Xcode gate runs five tests with one pass and four unsuppressed failures; SDK patch/fork approval is required before runtime work.

## 2026-11-16 00:22 – Reproduce stopped-round text loss through the public SDK
- Added full-JSON Chat Completions, Responses, and Anthropic fixtures with two tool calls and a finite recording transport; the SDK performs no tool execution or automatic continuation.
- Xcode builds and runs all three fixtures; each exposes missing public leading text in AnyLanguageModel 1.3.0. Failures remain visible and block the runtime cutover.

## 2026-11-16 00:16 – Pin AnyLanguageModel for the HTTP compatibility gate
- Added exact AnyLanguageModel 1.3.0 with the AsyncHTTPClient trait to the app target; hosted tests use the app's dependencies without duplicate product linkage.
- Recorded the API-based HTTP migration plan and preserved current runtime, platform minimums, and Swift language mode.
- Resolved JSONSchema 1.3.1, EventSource 1.6.0, and swift-syntax 602.0.0; retained the user-resolved Vapor 4.122.3 pin. The app and compatibility fixtures build without SDK patches.

## 2026-11-07 21:13 – Document MCP tool execution and archive the change
- Added the MCP section to `docs/architecture/tools.md`: catalog owner, tool naming, execution path, and Keychain credentials.
- Archived the OpenSpec change `add-remote-mcp-tool-execution` and synced its specs into `openspec/specs/mcp-tool-execution` and `openspec/specs/mcp-tool-sources`.

## 2026-11-06 10:13 – Persist MCP sign-ins and add the MCP tool catalog
- MCP OAuth credentials are now stored in the Keychain per source definition and restored after relaunch; Sign out and config changes delete them.
- Added the Core `MCPToolCatalog` that owns MCP source rows, inspection, and local/server runtime switching independently of Tools setup.
- Added per-source enable/disable stored in `mcpDisabledServers`; disabled sources show a Disabled state, are not inspected, and keep their authorization.
- The MCP tool catalog builds model tool definitions named `<serverName>__<toolName>` for ready sources, rejecting invalid or conflicting names while keeping them in the source row.
- The MCP tool catalog starts at launch and follows the selected LLM provider: a server-backed provider pauses local MCP inspection, any other provider reloads `mcp.json`.
- The MCP tool catalog can call advertised tools through per-call sessions with the stored sign-in; results reach the model as text with `[type mimeType]` lines for non-text content, and failures name the server and tool.
- Models now receive MCP tools: the UI catalog lists them after local tools, connected clients get them only with server tools enabled (client tools win on a name conflict), and unknown tool names are routed to the MCP catalog on every inference path.
- The Tools screen now shows the MCP catalog rows and forwards Reload, Sign in, Sign out, and enable commands to the catalog instead of inspecting sources itself; a test helper race in `SttSessionTests` that could hang the suite is fixed.
- MCP server rows have an enabled toggle and an expandable tool list that marks tools not offered to the model because of an invalid or conflicting name; an Xcode preview shows sample ready, disabled, sign-in, and failed rows.

## 2026-11-05 01:18 – Remove local stdio MCP sources
- Removed local stdio MCP servers, executable lookup, and their error codes; `mcp.json` entries with `command` now report an explicit config error.
- Replaced the MCP plan in `docs/tasks/mcp.md` with the OpenSpec change `add-remote-mcp-tool-execution`.

## 2026-11-04 22:00 – Use OpenAI-compatible base URLs as entered
- Removed automatic `/v1` stripping, re-adding, and URL normalization for OpenAI-compatible and LM Studio providers; the base URL is used exactly as entered.
- LM Studio now defaults to `http://localhost:1234/v1` and derives its native `/api/v1/models` endpoint from that `/v1` root, with an explicit error otherwise.
- Switched WhisperKit to the rebased `add-playback-callback` branch.
- Updated the OpenAI package to 0.6.0.

## 2026-08-16 02:52 – Simplify MCP tool sources
- Replaced the aggregate MCP runtime with independent per-source inspection, progressive results, isolated failures, and fresh reload behavior.
- Added source-scoped OAuth Sign in and Sign out with a shared claimed HTTPS callback on macOS and iOS, including actionable inline errors and detailed diagnostics in Help.
- Preserved local MCP configuration and authorization while switching between local and server runtimes, with remote-source support on iOS and explicit local-process rejection there.

## 2026-08-16 00:14 – Prepare shared MCP OAuth callback architecture
- Added the shared `valdis.app` associated domains required for the claimed HTTPS OAuth callback on macOS and iOS.
- Finalized the MCP source plan around typed inspection results, source-scoped SDK authorizers, stale-result rejection, and transient local/server runtime switching.

## 2026-08-04 16:27 – Inspect MCP servers in Tools setup
- Added parallel MCP server inspection with incremental ready, error, and loading snapshots so a stalled server does not block its peers.
- Replaced static MCP rows with live `mcp.json` results while keeping sample states in the preview client.

## 2026-08-04 12:05 – Keep TTS test stream iteration actor-isolated
- Used the actor-aware async iterator API in TTS session tests for Swift 6.4 concurrency checking.

## 2026-08-04 12:05 – Add MCP OAuth authorization coordinator
- Added explicit MCP sign-in through the default browser with a one-time loopback callback.
- Kept OAuth tokens in memory and invalidated retired token storage after sign-out to block late SDK writes.

## 2026-08-03 23:12 – Prototype MCP server status rows
- Added a compact static MCP row prototype with ready, error, and loading indicators plus server toggle placement.
- Added inline AppError guidance for the error-row layout while snapshot-driven live rows remain a separate task step.

## 2026-08-03 21:20 – Keep TTS playback lifecycle ordered
- Prevented late playback-start events from reopening TTS after stopping has begun.
- Made TTS owner-transition coverage deterministic with bounded event-stream acknowledgments.

## 2026-08-03 20:44 – Add remote MCP literal headers
- Added SDK `HTTPClientTransport` construction for remote MCP servers with literal `mcp.json` headers.
- Preserved SDK-owned HTTP and MCP headers while supporting static `Authorization`, `X-API-Key`, and other custom values.

## 2026-08-03 20:16 – Add local MCP stdio process bridge
- Added bounded local MCP process launch and teardown with a minimal environment and literal `mcp.json` overrides.
- Connected subprocess pipes to the Swift SDK `StdioTransport` and covered stdio round-trip plus forced termination.

## 2026-07-31 20:06 – Add selected Whisper model health
- Added provider-owned selected-model health checks that preserve ready local Whisper models without requiring a remote catalog.
- Separated Whisper catalog refresh from transcription readiness, restored STT immediately after provisioning, and surface unavailable models without allowing downloads.

## 2026-07-18 20:05 – Refresh package dependencies
- Updated Swift package resolutions, including Point-Free test support dependencies, so Xcode 27 beta no longer crashes while creating TCA `TestStore` instances.

## 2026-07-18 19:25 – Qualify OpenAI-compatible auth kind
- Qualified the OpenAI-compatible bootstrap auth kind to avoid Swift ambiguity warnings.

## 2026-07-18 19:24 – Update TCA package resolution
- Updated `swift-composable-architecture` to 1.26.0 and recorded the current Xcode macro approval diagnostic before continuing the migration.

## 2026-07-18 18:53 – Update swift-sharing compatibility
- Updated `swift-sharing` to 2.9.1 so the package resolves cleanly with the newer Swift compiler while keeping TCA pinned to 1.25.5.

## 2026-07-18 17:53 – Keep provider event streams Swift 6 clean
- Replaced direct async sequence function values in LLM provider event stream builders and adjusted Apple transcript switches for the newer FoundationModels enum behavior.

## 2026-06-21 18:52 – Split setup view components
- Split the capability setup screen into focused SwiftUI components so provider setup, resources, labels, and footers are easier to maintain.

## 2026-06-21 18:37 – Reorganize setup settings
- Added a General setup tab for shared language settings, split LLM setup into provider/model/prompts sections, and added a Tools setup footer.

## 2026-06-20 14:11 – Update WhisperKit compatibility
- Updated WhisperKit/TTSKit integration for the latest package revision, including removed STT error cases, non-frozen Qwen3 language/voice catalogs, and Swift concurrency-safe live transcription component handoff.

## 2026-06-19 20:35 – Polish Web Search setup controls
- Moved Web Search Keychain status into the secret fields, made the test action fit on iPhone as a text button, and switched setup forms to interactive keyboard dismissal.

## 2026-06-19 19:54 – Prefer SearXNG in Web Search setup
- Put SearXNG first in the Web Search provider setup flow and use it as the default provider for new Web Search settings.

## 2026-06-19 18:14 – Fix local attachment-only edits
- Allowed local message edits with attachments and empty text to pass backend validation, matching the chat reducer behavior and preserving attachment-only user messages.

## 2026-06-19 17:52 – Show active tool execution in chat
- Added shared tool execution status tracking for local tool calls and surfaced active/used tool names in the chat status indicator during an inference.
- Renamed the app-owned Web Search runtime tool to `app_web_search` while keeping the persisted `web_search` id stable.

## 2026-06-19 17:45 – Fix chat tool status lifecycle
- Reused the conversation activation path when the first draft message creates a new conversation, so tool execution status observation starts consistently for new chats.
- Cleared previously displayed tool names when a local conversation enters a new streaming response, preventing stale tool usage from appearing on responses that did not use tools.

## 2026-06-18 22:41 – Execute Web Search tool calls
- Routed live `web_search` execution through `WebSearchClient`, added stable `ok` / `no_results` / recoverable `error` tool outputs, and preserved cancellation plus fatal failure semantics with focused runtime tests.

## 2026-06-18 22:06 – Advertise Web Search availability
- Wired `web_search` into the client tool catalog and existing `client.tools.updated` snapshot path with separate Web Search intent, provider availability checks, and catalog invalidation after Web Search secret changes.

## 2026-06-18 21:36 – Add Web Search tool intent
- Added the persisted Web Search enablement intent, surfaced it in Tools settings, and introduced the initial `web_search` tool definition with LLM-facing schema, system instruction, and stable output contract for the next runtime wiring phase.

## 2026-06-18 21:36 – Support attachment-only composer submissions
- Allowed chat composer send/edit flows to submit attachment-only messages while preserving empty-draft guards and covering the send queue behavior with focused tests.

## 2026-06-17 23:17 – Add Web Search setup test action
- Added a `Test` action to the Web Search setup UI that validates the current Brave Search API or SearXNG configuration, including unsaved secret fields and current form settings, and cancels stale in-flight tests when settings change.

## 2026-06-17 22:47 – Add Web Search client
- Added the normalized Web Search client for Brave Search API and SearXNG with Keychain-backed secret resolution, AppError failure mapping, and focused request/auth tests.

## 2026-06-17 22:24 – Preserve macOS composer focus after Enter
- Kept the macOS chat composer focused after sending with Enter while preserving disabled-state guards for Return and paste handling, and kept iOS dismiss behavior when the composer becomes disabled.

## 2026-06-17 20:37 – Add Web Search settings UI
- Added the first Web Search settings increment in Tools with Brave Search API and SearXNG provider controls, Keychain-backed secret save/clear flows, SearXNG Bearer auth settings, and focused Tools settings test coverage.

## 2026-06-17 19:50 – Clarify SearXNG Bearer setup for Web Search
- Updated the Web Search task to use SearXNG `None`/`Bearer token` auth modes, document the Caddy split between Basic-protected HTML search and Bearer-protected JSON requests, and require `search.formats` to include `json`.

## 2026-06-17 19:07 – Plan Web Search and keep WhisperKit storage app-managed
- Added the Web Search implementation task covering the separate Tools UI section, Brave Search API and SearXNG settings, Keychain-backed secrets, runtime wiring, and focused tests.
- Pointed WhisperKit model discovery and tokenizer loading at the app-managed installables location so provider metadata and local transcription do not fall back to `Documents/huggingface`.

## 2026-06-17 10:22 – Move chat markdown rendering to Textual
- Replaced the legacy MarkdownUI chat renderer with Textual, removed the stale MarkdownUI package wiring, and updated Textual to the newer package version used by the app target.
- Added a code-block language toolbar with the copy control hidden behind a local feature flag while waiting for Textual selection-overlay support to make embedded buttons clickable.
- Changed long user messages to render an automatic preview with manual expand/collapse state scoped to the active conversation, avoiding live height measurement during chat scrolling.

## 2026-05-03 03:01 – Finish TTS session ownership cleanup
- Completed the `tts-owner` task by moving TTS playback ownership fully under `TtsSession`, keeping cancellation as normal control flow, and aligning restart-during-stopping behavior with the session-owned lifecycle.
- Kept the upper-layer speech/audio orchestration intentionally conservative: preserved the useful UI/STT coordination guards, documented the remaining UI-derived speech fields, and closed the owner-cleanup task after focused UI verification.

## 2026-04-29 04:35 – Fix macOS legacy attachment migration ordering
- Fixed macOS attachment migration to continue scanning all legacy roots after renaming the app-managed `Attachments` directory, so sandbox-era attachment files are still moved into `Application Support/Valdis/attachments` when both sources exist.
- Added targeted attachment migration diagnostics for legacy-root discovery, rename/move attempts, destination conflicts, and migration failures to make startup storage issues visible in logs.
- Updated project versioning for the next build.

## 2026-04-28 11:10 – Simplify storage path handling and attachment migration
- Simplified installable path handling so new model writes keep only relative `localPath` values under the app-managed installables root, and removed lazy/self-heal compatibility branches from installable reads and cleanup paths.
- Simplified attachment storage reads to use only the new `attachments` root, and narrowed legacy migration to an explicit `Attachments` -> `attachments` content move with `destination wins` conflict handling.
- Updated project versioning for the next build and left the current Tools setup view changes as part of this tree.

## 2026-04-27 00:55 – Tighten installable path persistence and preserve iOS legacy reads
- Stopped writing absolute `InstallableResource.localPath` values and now persist only relative paths under the app-managed installables base for newly downloaded payloads.
- Added an iOS-only self-heal on installable reads so legacy absolute paths already stored in SwiftData are rewritten to relative `Application Support` suffixes when first accessed after update.
- Kept macOS installable reads compatible with already persisted absolute paths while leaving legacy files in place, and continued eager macOS attachment-root preparation so sandbox-era attachments are copied into the new app-support location at launch.

## 2026-04-26 21:25 – Move MCP config to app support and harden local tool/runtime paths
- Moved MCP setup from an inline JSON preference to a managed `mcp.json` file in app support, replaced the multiline editor with `Edit mcp.json` and `Reload`, and surfaced file-backed validation through typed `AppError` states in the Tools setup flow.
- Added executable-resolution infrastructure for command-based MCP servers, including a default locator, Node-aware locator routing for `node`/`npx`, and path handling that preserves the user’s active toolchain precedence instead of forcing Homebrew/system bins first.
- Simplified the app-managed storage layout under `Application Support/Valdis`, introduced `attachments` and `models` roots with compatibility handling for legacy attachment/installable locations, and tightened MCP config validation so malformed server entries fail before runtime launch.

## 2026-04-26 17:31 – Follow WhisperKit default recommendation in STT setup
- Switched the STT setup “Recommended” Whisper model marker and auto-selection behavior from our local language-based heuristic to the `default` model reported by `WhisperKit`.
- Removed the now-unused Whisper recommendation helper code from setup and refreshed focused `WhisperSelectionFeature` / `WhisperSttCapability` regression coverage with `xcodebuild`.

## 2026-04-26 16:40 – Restore direct Ollama model selection on iOS and unfilter Whisper models
- Removed the iOS-only `Ollama` setup guard that kept the provider from becoming configured after a successful connection, so the LLM model picker now appears on iPhone/iPad the same way it does on macOS.
- Stopped filtering the WhisperKit-reported remote model list, allowing STT setup to surface the full provider inventory instead of hiding `.en`, `v2`, and non-turbo `large` variants.
- Refreshed Swift package metadata alongside the setup/provider changes and revalidated focused `CapabilitySetupFeature`, `WhisperSelectionFeature`, and `WhisperSttCapability` coverage with `xcodebuild`.

## 2026-04-16 21:39 – Move macOS storage root under app support and preserve legacy attachments
- Moved the macOS storage root under `Application Support/Valdis`, kept iOS on the previous container-local layout, and routed the SwiftData store plus installable model roots through the new macOS-only storage helper.
- Added a silent macOS migration for legacy attachments from the old sandbox container into the new app-specific root so existing user image payloads are copied forward without deleting the original files.
- Pointed `TTSKit` downloads at the app-managed TTS installables root and tightened the MCP/Node diagnostics to validate discovered `npx` candidates and prioritize `nvm`, Homebrew default, Homebrew versioned installs, then `fnm`.

## 2026-04-05 13:02 – Refresh button replaced with chat-list empty-state artwork
- Replaced the empty chat list `Refresh` button with a lightweight illustrated empty state built from an accented SF Symbol, so the first-run screen reads as welcoming UI instead of a manual recovery action.
- Simplified the empty-state copy to describe the expected chat-list behavior without suggesting a manual refresh step.

## 2026-04-05 10:30 – Adjust App Store LLM bootstrap defaults
- Moved the App Store bootstrap policy from runtime distribution detection to the compile-time `ENABLE_CLOUD_BOOTSTRAP` flag so cloud provider seeding is explicit per build flavor.
- Kept direct/dev builds on cloud bootstrap by default, while App Store-style builds can compile without that flag and skip seeding cloud API-key providers.
- Updated macOS bootstrap defaults so App Store-style builds prefer `Apple Foundation` only when Foundation Models are actually available, otherwise falling back to `Ollama`, and added focused bootstrap coverage for both branches.

## 2026-04-05 04:15 – Refactor chat audio runtime ownership and STT session lifecycle
- Reworked chat audio around a shared `ChatAudioRuntime` ownership model, moved lifecycle/config/session orchestration out of the reducer, and tightened repeated attach/detach, queued restart, suppression, and transcript-observation behavior around the new runtime-owned state machine.
- Hardened STT lifecycle boundaries across `SttSession`, `WhisperSttCapability`, and `WhisperTranscriberClient`, including generation-scoped terminal filtering, stale-start cleanup, token-aware recorder teardown, and non-throwing stop semantics for the current Whisper stop path.
- Expanded focused audio/STT regression coverage, documented the Whisper stop contract in architecture notes, and added a separate follow-up task for iOS interruption recovery semantics that should not reopen generic app-lifecycle-driven audio control flow.

## 2026-04-01 08:30 – Complete TCA deprecation migration and restore chat audio reducer wiring
- Removed the remaining `withState` usage across app code and tests, migrated the affected setup reducers onto `body` + `Reduce`, and finished the TCA 1.7+ observation cleanup in the main/chat/setup surfaces.
- Restored functional chat audio behavior after the migration by wiring `ChatAudioFeature` through an explicit reducer `body` and simplifying composer audio/speech observation so microphone actions flow through the feature again.
- Kept the non-OpenAI `max_tokens` fallback for chat-completions compatibility, replaced the deprecated App Store receipt lookup, and closed the `tca-migration` task after build and focused xcodebuild test verification.

## 2026-03-26 06:14 – Tighten Ollama empty-response diagnostics and TTSKit replay cancellation
- Taught the Ollama capability to decode `thinking` and `done_reason`, log structured diagnostics for truly empty assistant content, and surface a specific `thinking_without_final_answer` error only when the provider explicitly reports a non-`length` stop reason.
- Hardened TTS replay behavior by cancelling any in-flight synthesis before a new `speak` request and by ignoring stale `TTSKit` playback callbacks after stop/restart without breaking the normal `.cancelled` terminal event contract.
- Added focused regression coverage for the new Ollama empty-thinking response handling and revalidated focused TTS client behavior after the replay cancellation fix.

## 2026-03-24 19:40 – Default to Apple TTS during iOS bootstrap
- Switched the TTS selection bootstrap to choose `Apple TTS` by default on iOS while keeping `TTSKit` as the default on macOS.
- Updated focused bootstrap regression coverage so the TTS default-selection test now asserts the platform-specific provider.

## 2026-03-23 00:20 – Tighten avatar mouth caps and articulate Apple TTS lip sync
- Reworked `Apple TTS` synthetic amplitude into a more articulated envelope with clearer closed/open/accent segments so lip sync reads less like a constantly half-open mouth and more like speech-shaped motion.
- Capped avatar speech mouth opening at `0.5`, reduced the avatar speech amplitude remap to `input * 5`, and raised the default teeth/smile blend weights so lip and teeth motion stay visible without over-opening the jaw.
- Split `TtsKitPlaybackController` into its own file, kept the TTSKit amplitude helper explicit, and refreshed focused regression coverage for Apple TTS articulation, TTSKit amplitude scaling, and avatar mouth caps.

## 2026-03-22 19:45 – Add TTS runtime prewarm on audio entry
- Added a best-effort `TTS` prewarm path at audio-interaction entry, routed through the existing TTS session/runtime contract instead of Setup, with `Apple TTS` as an explicit no-op and typed `AppError` handling for `TTSKit` warm-up failures.
- Hardened `TTSKit` warm-up against real interaction races by avoiding active-playback engine replacement, deduplicating in-flight model loads, preserving cancellation semantics for shared loads, and taking the TTS session/selection snapshot atomically before prewarming.
- Extended focused regression coverage for chat audio entry, delayed microphone-reconnect starts, `TTSKit` warm-up/load behavior, and `Apple TTS` no-op prewarm semantics.

## 2026-03-22 10:30 – Harden TTS setup hydration and provisioning state
- Removed hot-loop avatar speak-level logging, kept the avatar speech path lightweight, and taught the setup UI to auto-select the first available voice/model option whenever a picker is rendered with an empty or invalid selection.
- Hardened TTSKit provisioning state against model switches by tagging download/provisioning responses with `modelId`, ignoring stale responses from the previous model, and routing model-switch cancellation through the normal download registry so incomplete payload bookkeeping still runs.
- Tightened TTS setup health checks to require both a complete installable snapshot and a real payload still present on disk before treating a TTSKit model as installed, with focused regression coverage for stale payloads and cross-model download races.

## 2026-03-22 09:25 – Tighten TTSKit selection, setup validation, and avatar speech flow
- Reworked the `TTSKit` selection contract so model identity lives in `resourceID`, voice identity stays in `TTSParams`, provider switching restores the right remembered resource, and TTS setup no longer flashes download state when only the voice changes.
- Moved TTS language support to the capability/session contract instead of inferring it from `TTSVoice.language`, surfaced unsupported TTSKit app languages directly in TTS setup with a jump back to the LLM language setting, and kept setup-health copy aligned with the new validation flow.
- Switched `TTSKit` speech amplitude to playback-aligned chunks from the WhisperKit fork, unified amplitude summary logging in `TtsSession`, simplified the avatar speech path to consume raw amplitude in one place, and refreshed focused TTS setup/session/chat regression coverage.

## 2026-03-22 02:35 – Add initial TTSKit setup and provisioning flow
- Added the first on-device `TTSKit` provider wiring on top of WhisperKit 0.17.0, including capability/session integration, voice inventory mapping, real amplitude streaming, pause-support gating, and typed `AppError` handling so TTS clients continue to work through the existing contract without provider-specific UI bypasses.
- Split TTS setup handling so `TTSKit` no longer falls into the Apple Spoken Content path, added provider-specific setup copy/footer, taught setup health to surface missing TTS models plus unsupported app languages through the shared `ChannelStatus` contract, and added Whisper-style TTS model download/cancel/remove wiring in the existing TTS setup flow.
- Added focused regression coverage for TTSKit capability startup, bootstrap/setup hydration, pause support propagation, setup-health validation, and TTS provisioning behavior; also moved future STT/TTS warm-up work into a separate `audio-prewarm` task instead of treating prewarm as part of Setup.

## 2026-03-21 22:45 – Simplify tools health-check copy and icon
- Replaced the tools row health-check symbol with `hammer.fill` so the status reads as a general tools check instead of a location-specific badge.
- Simplified the healthy tools copy to `Tools are ready.` while keeping the existing location-permission error text for cases where `nearby_places` still needs access.
- Updated focused setup-health tests to match the new tools row presentation contract.

## 2026-03-18 03:45 – Remove RealtimeRoutesError and tighten registry app-error contracts
- Removed `RealtimeRoutesError` from the app/runtime contract and switched realtime route/provider request paths to throw scoped `AppError` values directly instead of routing through a legacy enum bridge.
- Tightened realtime tool-error ingestion so untyped `tool.execute.error` payloads are rejected as malformed protocol data, while typed payloads continue to round-trip through `AppError`.
- Stabilized TTS/registry startup failure behavior by surfacing unsupported TTS startup errors synchronously during selection, preserving scoped typed failures across session access and reconnect/disconnection flows, and re-baselining the focused regression tests.

## 2026-03-18 02:50 – Remove legacy provider and capability error types
- Replaced the remaining STT runtime/provisioning error paths with scoped `AppError` / `AppErrorCode.stt` semantics and deleted the legacy `CapabilityError` and `ProviderError` types.
- Updated STT chat/setup ingestion plus registry/session boundaries to consume typed `AppError` values directly instead of bridging through legacy provider/capability wrappers.
- Refreshed focused tests and registry support doubles to assert `AppError`-based behavior, leaving no remaining `ProviderError` / `CapabilityError` references in app or test Swift sources.

## 2026-03-18 00:05 – Migrate TTS runtime errors onto scoped AppError semantics
- Replaced TTS `CapabilityError` / `ProviderError` flows with scoped `AppError` codes across capability factory, runtime playback, session access, and speech UI so TTS now uses typed setup/session/lifecycle failures end-to-end.
- Split TTS setup failures from session-state failures by introducing scoped TTS setup codes plus TTS-scoped session cases, preserving typed stable-code round-tripping while avoiding misleading reconnect/outage messaging for provider misconfiguration and intentional resets.
- Added focused regression coverage for TTS playback error presentation, session-access failures, teardown event typing, and realtime stable-code ingest for the new TTS contract.

## 2026-03-17 20:25 – Tighten AppError transport and response failure contracts
- Moved realtime error transport semantics under `AppError`, removed `RealtimeErrorPayload` semantic helpers, and switched websocket route/emitter paths to build typed error payloads directly from `AppError`.
- Removed broad top-level realtime error broadcasts from local conversation and inference lifecycle paths, keeping response failures on `ConversationResponseFailedEvent` and persisted conversation failures on `conversation.updated` with typed state.
- Preserved request correlation and legacy-message behavior by routing top-level server-backed transport errors by `request_id`, restoring fail-all handling for unscoped transport failures, and avoiding synthetic persisted app-error codes for untyped response failures.

## 2026-03-16 15:40 – Keep device-only tools off server-backed realtime host execution
- Added `is_device_only` to the realtime tool-definition contract with backward-compatible codec handling and marked `current_date_time` plus `nearby_places` as device-only in the shared client-tool metadata.
- Filtered device-only server-local tools out of all realtime/server-backed inference runtime catalogs while leaving the local flow unchanged, so host execution no longer overrides the requesting device context for date/time and location tools.
- Added focused regression coverage for realtime filtering, continued non-device server-tool merge behavior, local-flow preservation, and `ToolDefinitionDTO.is_device_only` codec round-tripping.

## 2026-03-17 14:30 – Tighten AppError and realtime error contracts
- Reworked the active AppError migration across LLM, realtime, and route flows: replaced broad legacy/session mappings with scoped `AppErrorCode` cases, removed several string-only error paths, and tightened local-vs-server error semantics so local provider/session mismatches no longer surface as realtime server failures.
- Unified more realtime failure payloads around typed `RealtimeErrorPayload`, including title-regeneration failures, provider model-list failures, and tool execution outcomes, while adding request correlation to top-level realtime errors for request/response command paths.
- Simplified the tool execution wire contract by splitting terminal failures out of `tool.execute.result`, removing the old model-list warning side channel, and updating the app-error task checklist to reflect the completed non-server-backed LLM and realtime-contract milestones.

## 2026-03-17 01:51 – Replace inference session errors with explicit AppError semantics
- Removed `InferenceSessionsError` from runtime flow and replaced it with explicit `AppError` session semantics split across local provider runtime, server-backed realtime session availability, and hard provider-mismatch failures.
- Centralized recoverable session classification in `AppErrorCode` so chat resume, inference lease handling, and server-backed observation no longer drift on which disconnect/handshake/TLS failures should quietly retry.
- Expanded `docs/tasks/app-error.md` into the active migration plan and documented the failure modes from this iteration, including the rule to avoid generic error mappers that guess semantics from partial session context.

## 2026-03-16 14:45 – Narrow iOS App Store provider surface
- Hid cloud API-key LLM providers from the iOS setup flow while keeping LM Studio visible, stopped seeding those cloud providers on iOS, and treated hidden providers as unavailable when listing models.
- Updated the App Store review notes/description to emphasize Apple Foundation Models and Mac-hosted flows instead of direct cloud-provider setup on iOS.
- Added a follow-up task plan for `device-only` tools in realtime so host-only routing does not override request-device context for date/time and location tools.

## 2026-03-15 13:22 – Remove LLM capability app-error mapper from runtime flow
- Moved capability/provider ingestion onto direct `AppError` flow by teaching domain-specific capability errors to convert themselves at the boundary, so Apple Foundation, OpenAI-compatible, Anthropic, Ollama, and inference tool-loop paths no longer route through `LlmCapabilityAppErrorMapper`.
- Deleted `LlmCapabilityAppErrorMapper` entirely after switching provider/runtime code to build `RealtimeErrorPayload` from an already-formed `AppError`, keeping transport serialization separate from capability-specific error semantics.
- Replaced the mapper-specific tests with direct `AppError`/transport coverage and tightened a flaky setup-health test that was reading `SetupAggregator` state before its async startup observers had produced the first derived snapshot.

## 2026-03-15 13:12 – Split AppError transport serialization out of LLM mapper
- Stopped using `LlmCapabilityAppErrorMapper.realtimePayload(for:)` in tool/runtime/provider event-stream paths and introduced a dedicated realtime transport helper that serializes an already-formed `AppError` into `RealtimeErrorPayload`.
- Kept `LlmCapabilityAppErrorMapper` only for compatibility ingestion of legacy capability/provider errors while moving OpenAI-compatible, Anthropic, Ollama, and Apple Foundation response-event builders onto the dumb transport serializer.
- Updated mapper tests to assert the new split explicitly and re-ran the full test suite against the narrower contract.

## 2026-03-15 12:55 – Freeze tool runtime pattern in a reusable skill
- Added a dedicated `docs/skills/tool-runtime` skill that captures the current tool architecture: ownership, merge policy, unified outcome contract, distributed request/result/abort flow, skip semantics, and minimum test coverage for future tools.
- Marked the remaining documentation-only rollout/pattern checklist items complete in `tools.md` and `tools-v2.md`, since `current_date_time` and `nearby_places` now serve as the canonical examples and the reusable pattern is explicitly documented for follow-up tools.

## 2026-03-15 12:48 – Add remote tool abort stop-path for non-skip cancellation
- Added a dedicated `tool.execute.abort` realtime event so remote client-owned tools now receive an explicit stop signal when the server times out, cancels, or otherwise abandons a pending request outside conversation-level skip semantics.
- Wired the client transport observer to cancel tracked tool execution tasks on abort and to remember early aborts long enough to suppress a later delayed `tool.execute.request`, closing the abort-before-request race under websocket backpressure.
- Added broker, transport-registry, and codec coverage for the new abort path, then re-ran the full test suite against the final contract.

## 2026-03-15 12:18 – Remove request-scoped tool cancel from realtime design
- Removed `tool.execute.cancel` from the active realtime protocol surface, codec, transport observer, server routes, and broker wiring so client-owned tool execution now relies only on `tool.execute.request/result` plus conversation-level skip semantics.
- Replaced stale or unadvertised client-tool admission with an explicit `tool.execute.result` failure carrying `toolExecutionUnavailable`, instead of sending a request-scoped cancel for a tool that never started.
- Deleted the remaining cancel-specific tests/helpers, updated broker/coordinator/inference coverage to the final contract, and completed the last unchecked item in `tools-skip`.

## 2026-03-15 12:15 – Switch remote skip propagation to conversation-level fan-out
- Routed `conversation.tools.skip` through the realtime transport observer into the client-tools coordinator, so the client now cancels its own active tool executions for the matching conversation/response without waiting for a request-scoped cancel from the server.
- Switched the server skip path to fan out `conversation.tools.skip` to affected realtime clients before neutralizing pending broker executions, making the conversation-level event the primary remote propagation path while leaving `tool.execute.cancel` only as a compat path for non-skip cancellation scenarios.
- Added registry, coordinator, broker, and inference coverage for the new propagation path, then marked the remaining remote/client parity `tools-skip` checklist items complete.

## 2026-03-15 12:05 – Finish fast remote tools-skip neutral completion
- Extended the realtime client-tool broker so a conversation skip can resolve already pending remote tool executions immediately as neutral results on the server while still sending the existing request-scoped cancel as a temporary transport bridge to the remote runtime.
- Wired `conversation.tools.skip` handling in realtime routes to fan into that broker for the active response, so skip no longer waits for an in-flight remote tool to finish or cancels the whole inference path.
- Added broker and inference-stream coverage for remote skip neutralization, then marked the corresponding `tools-skip` task checkbox complete.

## 2026-03-15 12:00 – Finish fast local tools-skip neutral completion
- Extended local tool execution runtime guards so an already running host-side tool now races not only timeout but also the conversation-scoped `skip tools` flag, converting skip-driven cancellation into the tool’s neutral result instead of failing or cancelling the whole inference.
- Kept the scope local-only by wiring the new guard into the host executor path while leaving remote broker propagation unchanged for the next step.
- Added full-`make test` coverage for the in-flight local-tool skip case and marked the corresponding `tools-skip` task checkbox complete.

## 2026-03-15 12:05 – Add runtime skip-tools gate for active inference
- Added conversation-scoped runtime skip state keyed by the active `conversation_id`/`response_id`, so the host can mark the current inference as `skip tools` without coupling the business decision to per-request tool transport IDs.
- Short-circuited any new tool calls after skip to return neutral results instead of executing the tool, and threaded the active response identity through the inference runner so the skip state is reset and validated per active run.
- Added full-`make test` coverage for runtime skip admission and tool-loop short-circuiting, then marked the corresponding `tools-skip` task checkboxes complete.

## 2026-03-15 11:47 – Add conversation-level tools-skip protocol surface
- Added the first `conversation.tools.skip` realtime event surface across event types, codec, server routing, websocket logging, and LLM session mapping so the skip-tools flow now has a conversation-level protocol contract independent from request-scoped `tool.execute.cancel`.
- Marked the corresponding `tools-skip` task checkbox complete and updated the existing server-backed/chat consumers to treat the new event as an explicit no-op until runtime skip ownership lands in the next step.

## 2026-03-15 11:40 – Finish nearby places runtime and prompt wiring
- Completed the `nearby_places` runtime around live current-location lookup, dual nearby search, structured tool results, and end-to-end tool-loop coverage for local inference.
- Refined the nearby search contract with category-aware POI search, text search concatenation, radius-range filtering, language-aware tool instructions, and controlled recoverable failures that no longer misclassify Maps search failures as user location problems.
- Aligned prompt/session and realtime tests with the final contract by removing brittle full-string assertions and old settings-revocation cancellation expectations that no longer match the conversation-level tool lifecycle.

## 2026-03-15 03:58 – Clean up nearby-places task scope
- Removed the duplicated cross-cutting V2 rollout checkbox from `docs/tasks/nearby-places-tool.md` so the nearby-places task no longer mixes its own runtime work with the separate `tools-v2` architecture rollout.
- Marked the nearby-places prompt-rule documentation checks complete after confirming the rule lives in `systemInstruction` and does not leak into `ToolDefinitionDTO.description` or the tool schema.

## 2026-03-15 03:30 – Unify request-scoped tool cancellation across realtime flow
- Replaced the remaining response-scoped revoke behavior in client-owned tool execution with request-scoped `tool.execute.cancel`, so admission failures and mid-response tool revocations now cancel each in-flight tool request explicitly instead of collapsing through response-level cancel semantics.
- Hardened cancellation propagation across the broker, tool loop, and outer inference runner so local task cancellation and remote tool revocation surface as proper response cancellation rather than degrading into `streamEndedEarly`.
- Aligned server-side realtime routing with the new request-scoped contract by validating cancel ownership against the originating `clientId`, while keeping the broker/result path and focused tests consistent for multi-request and revoke scenarios.

## 2026-03-15 02:40 – Split tool registry/catalog and narrow client-tools lifecycle ownership
- Split the old mixed client-tools catalog into a runtime `ClientToolRegistry` and a DTO-focused `ClientToolDefinitionCatalog`, moved concrete availability checks onto each tool, and threaded a shared execution context through the registry-driven runtime path without tool-specific executor branches.
- Narrowed the client-owned tools lifecycle on the client by moving realtime transport/event shaping behind `ClientToolsTransportClient`, moving advertised-snapshot refresh into `ClientToolsAdvertisedSnapshotDriver`, and removing leftover helper layers such as `ClientToolExecutionDispatchHost` and `ToolFailureBoundaryClassifier`.
- Restored init-time tool request handler wiring in app bootstrap so server-backed sessions no longer have a startup race where inbound client-tool execution requests can arrive before the handler is installed.

## 2026-03-15 00:04 – Tighten client-owned tool lifecycle and document Tools V2
- Reworked client-owned tool execution around an advertised-snapshot admission contract, centralized revoke-driven cancellation, and a transport/runtime path that preserves cancellation and tool-failure boundaries instead of revalidating availability ad hoc mid-flight.
- Hardened the first live `nearby_places` runtime path around structured failure semantics, cancellation propagation, realtime request/result/cancel plumbing, and the associated targeted regression coverage.
- Added the `docs/tasks/tools-v2.md` architecture task and tightened repository rules around `AppError` as the only app/runtime error contract with no synthetic `NSError`.

## 2026-03-14 07:42 – Stabilize nearby_places schema contract
- Fixed `nearby_places` tool input schema to a stable object contract with required `query`, optional `category`, and `additionalProperties: false`.
- Replaced the old string stub output with a stable structured nearby-places payload (`status`, `query`, `places`) and aligned live executor validation with the new input contract.
- Added targeted executor tests for structured nearby output and invalid/missing input handling, and marked the corresponding nearby-places task checkboxes complete.

## 2026-03-14 07:15 – Apple setup language checks and tool-driven prompt rebuild
- Moved Apple LLM setup language validation to local model-metadata checks (`supportedLanguages`) so mismatch is derived from selected inventory/app language and shown directly in setup UI.
- Unified setup language UX around `AppLanguage`: app language picker now keeps generic `zh`, mismatch copy uses readable English language names, and TTS voice labels disambiguate duplicate names with locale-aware suffixes.
- Reworked Apple stateful prompt/session rebuild flow so tool enable/disable and tool instruction changes force rebuilding prompt instructions/history through the orchestrator path instead of carrying stale tool-specific guidance.
- Added/updated focused setup and Apple stateful prompt tests for LLM/TTS language matching, readable copy, and tool-instruction rebuild behavior.

## 2026-03-14 23:10 – Rename location tool to nearby places
- Renamed the user-facing local tool surface from `location` to `nearby_places` across runtime dispatch, provider payload wiring, setup UI, and task documentation while keeping the existing location-permission flow unchanged.
- Updated focused tool-loop, provider, setup, and realtime tests to use the new tool name and nearby-places copy consistently.

## 2026-03-14 22:22 – Apple Foundation native tool wiring and transcript fixes
- Added Apple Foundation native tool adapters backed by the existing tool executor, preserved structured tool outputs in Apple transcripts, and kept stateful Apple sessions carrying their registered native tools across tool-loop continuation.
- Threaded client-owned tool context through LLM inference requests so Apple stateful, title, and summary sessions exclude realtime client tools from host-native registration instead of bypassing the client execution contract.
- Added focused coverage for Apple transcript encoding, native tool registration/filtering, overflow session wiring, and the first executor-backed `location`/`current_date_time` tool path.

## 2026-03-13 06:14 – Location permission gating and settings recovery
- Added the first `location` permission-gating flow in `Tools`: enabling the tool now requests system authorization, setup/health surfaces keep the tool unavailable until access is granted, and denied access is reflected consistently in the client tool snapshot instead of advertising a broken tool as available.
- Routed setup health recovery to the first failing settings tab, added a `Tools` tab failure badge for denied location access, and surfaced a direct `Open System Settings` action next to the location warning so permission recovery stays on the relevant screen.
- Unified system-settings opening behind a shared `SystemSettingsClient`, added a microphone-permission recovery alert with `Open Settings`/`Cancel`, and hardened location authorization observation against stale observer races during rapid view teardown.

## 2026-03-13 02:58 – Guard server-tool merge against disabled client date-time
- Added regression coverage for the server-backed tool merge path so a client-advertised disabled `current_date_time` suppresses the host-local tool with the same runtime name even when `Use server tools` is enabled.
- Verified the runtime catalog still keeps unrelated tools available in that scenario instead of disabling the whole tool set.

## 2026-03-13 02:49 – Surface unreadable LLM credentials during preflight
- LLM session preflight now turns unreadable stored credentials for providers that fail on credential-read errors into a structured `provider.credentialUnavailable` session failure instead of silently idling.
- Moved the preflight policy to `ProviderSnapshot.failsPreflightOnCredentialReadError`, keeping `Anthropic`/required OpenAI-compatible providers strict while leaving optional-auth providers such as `Ollama` on their existing non-fatal path.
- Added focused registry coverage for both paths: unreadable `Anthropic` credentials fail fast, while unreadable `Ollama` credentials still allow session startup.

## 2026-03-13 02:08 – Tool event-only cleanup and terminal failure guard
- Removed the terminal-only LLM bridge API from capability/session layers, deleted the old response-result collector, and aligned production/test inference paths on the event-stream contract without restoring the legacy terminal surface.
- Reworked server-backed event handling so early stream termination now cancels and clears pending remote response state correctly, while synthesized server-backed failures keep structured `AppError` metadata for UI classification and recovery messaging.
- Restored the terminal-event guarantee for truncated inference streams by synthesizing `streamEndedEarly` failures in the event-only runner path and updated the test target to build against the new event-stream APIs.

## 2026-03-13 00:20 – Server-backed client tool round-trip and cancellation plumbing
- Added server-backed client tool execution round-trip with `tool.execute.request`, `tool.execute.result`, and `tool.execute.cancel`, so host-side tool loops can now delegate client-advertised tools back to the connected client and continue provider execution without host-side surrogate execution.
- Hardened correlation and cancellation semantics across the new realtime tool path: pending executions are tracked by both `request_id` and `response_id`, duplicate request IDs are ignored, per-response cancel propagates to the client, timeout-driven cancels avoid spurious races, and transport/session teardown now cancels the actual in-flight client tool task.
- Migrated the remaining top-level production inference consumers to the event-stream contract and added the unsupported-event compatibility boundary, while preserving Apple overflow handling, server-backed observer cleanup, and client-tool error context/message propagation through the realtime boundary.

## 2026-03-12 19:57 – Event-stream top-level migration and realtime compat boundary
- Migrated the remaining production inference consumers onto the `AsyncStream<InferenceEvent>` contract, including `InferenceSessionsClient`, server-backed inference observation, title generation, and overflow/summary paths, while keeping the old terminal bridge out of the active production flow.
- Added a realtime compatibility boundary for unsupported inbound event types so mixed-version protocol mismatches now surface a structured `realtime.unsupportedEvent` guidance error instead of a generic decode failure.
- Hardened the new event path around Apple overflow retries and server-backed observation lifecycle: overflow retries preserve streaming while failing cleanly on malformed early termination, and stale remote observers are now cancelled and cleaned up on disconnect/provider changes.

## 2026-03-12 15:30 – Tool loop runtime wired with first live tool and Ollama fallback patch
- Added the first live runtime tool `current_date_time`, wired it through the host-side tool executor, and covered the end-to-end tool loop path with focused executor and inference tests.
- Hardened `Ollama` tool-call handling by preserving native `tool_calls` and applying a narrow compatibility patch for exact tool-call JSON payloads emitted in assistant content, so those payloads no longer persist into conversation history as final assistant text.
- Fixed tool-output and date-time follow-up regressions by preserving plain string append-back payloads and making current-date tests and time-zone lookup behavior deterministic under test while staying dynamic at runtime.

## 2026-03-12 00:17 – Provider-facing tool execution wired across LLM capabilities
- Enabled provider-facing tool payload wiring for OpenAI-compatible, Anthropic, Ollama, and Apple Foundation inference paths, so `LlmInferenceRequest.tools` now reaches provider requests/transcripts when the selected model supports tools.
- Fixed Ollama model-support caching so models that do not advertise `tools` no longer receive tool payloads after `/api/show` capability probing.
- Updated focused provider tests and task acceptance to reflect the completed rollout boundary: provider-facing tool execution is in place, while real tool execution/runtime remains a follow-up.

## 2026-03-11 23:40 – Prepared execution stream for tool and streaming events
- Extended `InferenceEvent` beyond terminal results with response-scoped non-terminal event shapes for text deltas and tool calls, so upcoming tool loop and streaming work can stay on the same execution-event pipeline.
- Added an in-memory `InferenceResponseEphemeralStateStore` and wired lifecycle consumption through raw `InferenceEvent`, giving response-scoped ephemeral state for future UI like `tool is being called` without persisting it into conversation history.
- Simplified `InferenceRunner.run` to consume the execution stream directly, removed the now-unused terminal-result collector, and added focused tests for non-terminal event bridging and ephemeral-state cleanup on terminal events.

## 2026-03-11 23:05 – Response lifecycle moved to event consumers
- Moved terminal response side effects out of `InferenceRunner` into a dedicated `InferenceResponseLifecycleHandler`, so persistence, state updates, and realtime emission now live in an event-consumption layer instead of inside the runner.
- Switched `LocalMessageFacet` to consume `AsyncStream<InferenceEvent>` directly and apply the current conversation lifecycle through the handler while keeping the facet as the orchestration entry point.
- Updated focused local-message and inference tests to cover the new consumption path and preserve the existing completed/cancelled behavior.

## 2026-03-11 22:45 – Inference result bridge for execution events
- Added an explicit `InferenceEventResultCollector` bridge so `InferenceRunner.run` now collects the terminal `AsyncStream<InferenceEvent>` back into `LlmResponseResult` and reuses the existing response lifecycle with a small diff.
- Added focused bridge coverage to confirm the current persistence/finalization path still works when driven through the new execution-event stream.
- Added a local `tmp/` workspace folder to `.gitignore` for test logs and other throwaway artifacts created during local agent runs.

## 2026-03-11 22:10 – Inference execution events baseline
- Added a terminal `InferenceEvent` stream model to `InferenceRunner` so inference execution now emits `completed`, `failed`, and `cancelled` events before the later tool-loop and streaming work lands.
- Moved the runner onto event consumption internally while preserving the existing response side effects, and fixed the new path so immediate cancellation still cancels the underlying inference task.
- Switched thrown inference failures on the event path to structured `AppError`-backed payloads with preserved `error_type` details, then added focused tests for completed events, typed failures, and fast cancellation.

## 2026-03-11 02:42 – Apple tools wiring deferred until tool loop
- Disabled Apple Foundation tool-definition injection in runtime transcripts and stateful sessions so Apple no longer advertises tools before tool-call responses are handled.
- Updated Apple Foundation tests to reflect the current rollout boundary: runtime tool propagation exists, but provider-facing tool execution remains deferred with the other providers until the shared execution-event/tool-loop work lands.

## 2026-03-11 02:45 – Tools phase boundary clarified
- Refined `docs/tasks/tools.md` so Increment 4 now ends at runtime tool-catalog propagation into `LlmInferenceRequest.tools`, without implying provider-facing tool execution is already enabled.
- Moved provider-facing tool execution for OpenAI-compatible, Anthropic, Ollama, and Apple Foundation into a new follow-up `5.5` step after the execution-event/tool-loop architecture work.

## 2026-03-11 02:05 – Tools runtime groundwork and execution-plan follow-up
- Added the global `Use tools` gate to tools settings, realtime client snapshot propagation, and runtime tool-catalog resolution in the execution path, with `client.tools.updated` now carrying `tools_enabled` plus the effective client snapshot.
- Moved runtime merge policy out of the websocket helper layer so local and realtime execution paths resolve tools consistently through `LocalMessageFacet`.
- Tightened the current rollout boundary by keeping provider-facing tool payloads disabled for OpenAI-compatible, Anthropic, and Ollama until tool-call response handling exists, while leaving Apple Foundation wiring in place.
- Reworked `docs/tasks/tools.md` to describe the honest current phase-4 status and added a concrete follow-up implementation plan around an `InferenceEvent` / richer `LlmInferenceResult` execution stream.

## 2026-03-10 21:40 – Client tools payload aligned with MCP-style definitions
- Extended `client.tools.updated` so each tool definition now includes `description`, `input_schema`, and `enabled` alongside `id` / `name` / `display_name`.
- Changed the local client tools snapshot to publish all known tools with explicit enabled state, so disabling a client-side tool like `location` is sent to the server as an explicit policy choice instead of relying on tool absence.
- Updated realtime logging and focused tests to match the expanded tool-definition contract and the new disabled-tool snapshot semantics.

## 2026-03-10 21:00 – Client tools session propagation baseline
- Added session-level `client.tools.updated` propagation for server-backed LLM connections, including resend on tools settings changes and server-side per-connection snapshot storage/cleanup.
- Added the initial client tools coordinator and realtime transport types for the phase-3 tools snapshot flow, while keeping the flow outside `LocalMessageFacet`.
- Refined the MCP servers settings copy with a dedicated documentation link from `AppEnvironment` and moved the advanced-usage helper text into the section footer.

## 2026-03-10 20:35 – Server-settings validation and iOS editor contrast follow-up
- Fixed LLM setup health validation so server-backed provider setup no longer reports `Model not selected` when `Use server inference settings` is enabled and the server owns model/settings selection.
- Improved `SettingsMultilineTextEditor` contrast on iPhone by switching to a stronger grouped-background fill and adding a subtle border, which makes the MCP JSON editor visible in dark mode.

## 2026-03-10 20:25 – Tools settings UI and persisted phase-2 baseline
- Added a new `Tools` step in settings and initial setup with the `wrench.and.screwdriver` tab icon, a phase-1 `Location` local tool toggle, `Use server tools`, and an MCP servers JSON editor with validation and disabled-state copy.
- Added persisted tools settings in `AppSettingsFeature`/`DefaultsService` for enabled local tools, `Use server tools`, and raw MCP JSON, and introduced a dedicated `ToolsSettingsFeature` reducer to drive the screen state and MCP draft/save flow.
- Fixed the shared multiline settings editor bridge so disabling it now removes focus and stops further text entry in the underlying AppKit/UIKit text views.

## 2026-03-10 17:03 – Location baseline enabled and settings editor extracted
- Enabled the initial project baseline for location-aware tools on iPhone: location resource access is on, `NSLocationAlwaysAndWhenInUseUsageDescription` explains nearby-question usage, and the app keeps only the existing `audio` background mode instead of enabling continuous background location updates.
- Extracted a reusable `SettingsMultilineTextEditor` from the global system prompt UI so the upcoming `MCP servers` JSON editor can reuse the same settings-style multiline control with configurable height.
- Clarified `docs/tasks/tools.md` that phase 1 already includes a multiline MCP JSON editor and that permission-gated tools should show explanatory text under their toggle telling the user they still need to confirm system permissions.

## 2026-03-10 16:33 – Tools task clarified for MCP visibility and tool identity
- Updated `docs/tasks/tools.md` so `MCP servers` stays visible but disabled with explicit explanation when `Use server tools` is enabled, instead of allowing the section to be hidden.
- Clarified tools identity semantics in the task: app settings persist enabled tools by stable `id`, runtime snapshots carry `id` / `name` / `displayName`, merge conflicts resolve by runtime `name`, and acceptance now explicitly requires re-sending `client.tools.updated` when tool settings change during an active session.

## 2026-03-10 01:59 – Tools task rewritten around UI-first flow
- Replaced the broad tools architecture draft with a narrower `docs/tasks/tools.md` focused on `Settings > Tools`, persisted app settings via `AppSettingsFeature`/`DefaultsService`, post-handshake `client.tools.updated`, and server-side merge policy for client/server/MCP tools.
- Documented execution boundaries so `LocalMessageFacet` remains the response entry point, `RealtimeEventEmitter` is reused for tool events, and tools-side session state/correlation stays next to websocket session handling instead of spreading across conversation call sites.

## 2026-03-07 05:33 – Global prompt editor switched to native TextEditor
- Replaced the settings `Global System Prompt` input from `PlatformTextEditor` to a native SwiftUI `TextEditor` while preserving the existing character limit and container styling.

## 2026-03-07 05:25 – Global prompt editor background fallback
- Added a solid system background fill for the `Global System Prompt` editor container (`textBackgroundColor` on macOS, `secondarySystemBackground` on iOS) to reduce visual artifacts in settings.

## 2026-03-07 04:09 – Global prompt tests completion and resilient voice-hint assertion
- Added focused coverage for global system prompt policy limits (`4096` chars constant, `512` tokens validation outcomes).
- Extended server-backed chat tests to assert global prompt source switching for resume/edit flows (`Use server inference settings` on/off).
- Hardened unknown voice-hint stateless prompt test to assert stable `masculine` marker instead of brittle full instruction text.
- Completed the last checkbox in `docs/tasks/user-system-prompt.md` for test coverage.

## 2026-03-07 03:41 – Global prompt UI polish, token counter live default, and 1.5.0 bump
- Added `PlatformTextEditor` text-size mode (`small`/`normal`) and wired `small` for `Global System Prompt` settings while keeping composer input at `normal`.
- Fixed server settings layout on iOS: `Use server inference settings` now appears before `Global System Prompt`, and local prompt/settings sections are hidden when server settings ownership is enabled.
- Fixed macOS editor update path to reapply dynamic font-size changes in `updateNSView`.
- Fixed setup prompt save validation wiring by providing a real `TokenCounterClient` live dependency default (instead of `unimplemented`) for view-level dependency resolution.
- Updated project versioning to `MARKETING_VERSION = 1.5.0` / `CURRENT_PROJECT_VERSION = 20260307.3`.
- Removed explicit masculine/feminine Russian example lines from voice-style system prompt instructions.

## 2026-03-07 03:05 – Global system prompt for all providers
- Added a global user-configurable system prompt in app settings and moved prompt ownership out of `LLMParams`.
- Wired global prompt propagation through local and server-backed inference flows, including websocket contracts (`conversation.response.create` and edit/retry envelope paths).
- Added a dedicated `Global System Prompt` section above provider params with separate `Save`, hard `4096` char input limit, and save-time `512` token validation alert.
- Extracted cross-platform editor base into `PlatformTextEditor` and migrated `MultilineTextInput` to use it.
- Updated targeted tests for new APIs (`AppSettingsClient` closure shape and `PromptOrchestrator.makeEnvelope` signature).

## 2026-03-06 03:36 – Server-backed settings task closure and test hardening
- Added focused tests for server-backed inference ownership paths (history resume/edit), explicitly setting `useMacInferenceSettingsForServerBacked` where client-owned overrides are expected.
- Added `AppSettingsFeature` default-state coverage for `Use Mac inference settings = on`.
- Hardened stateless prompt assembly test for unknown voice hint by asserting key instruction fragments instead of brittle full-block matching.
- Archived completed task doc to `docs/tasks/done/server-backed-settings.md` and documented accepted deferred UI-policy test debt (manual QA confirmed).

## 2026-03-06 03:15 – Server-backed inference settings ownership toggle
- Added `Use Mac inference settings` in iPhone app settings for connected `server-backed` provider sessions (default `on`), with UI ownership behavior that hides/shows model and params controls.
- Wired server-backed request policy to omit client model/`LLMParams` overrides when the toggle is `on`, and keep existing client override behavior when it is `off`.
- Extended realtime/server-backed payload compatibility by making model override optional and resolving host model/params on Mac runtime when model is not provided.
- Added explicit no-fallback guard in server-backed resume flow: when Mac settings toggle is `off` and client model selection is missing, resume fails with user-facing `Missing model selection` instead of silently using host settings.
- Updated realtime connection recovery copy to mention server password verification.

## 2026-02-25 05:13 – LM Studio chat error handling and user-content shape
- For OpenAI-compatible chat requests, text-only `user` messages now encode as string content; multipart `contentParts` is used only when image parts are present.
- LM Studio middleware now converts `{"error": ...}` chat payloads into a normalized chat error result, so user-facing flow surfaces provider error text instead of `Decoding chat response failed`.
- Removed temporary full raw-response logging and kept concise response metadata logging for LM Studio chat failures.
- Removed LM Studio model-list fetch/decode logging to keep provider inventory flow silent outside explicit failures.

## 2026-02-25 02:28 – LLM temperature parameter in setup and inference
- Added `temperature` to `LLMParams` with default `0.7` and clamp/sanitization support.
- Added a dedicated setup control for `temperature` and surfaced it in provider settings (above prompt controls).
- Wired `temperature` through inference requests, including server-backed and Apple Foundation stateful/title/summary generation paths.
- Added/updated focused tests for setup state wiring and stateful overflow test doubles.

## 2026-02-24 22:18 – LM Studio listing/setup hardening and provider-specific split
- Switched LM Studio model inventory to native `/api/v1/models`, filtered to `type == "llm"`, and mapped `capabilities` to image/tools support.
- Added robust LM Studio decoding for mixed payload shapes (including string `architecture`) plus targeted debug logging for raw models response and decode failures.
- Introduced LM Studio-specific URL normalization flow: shared base strips only trailing `/v1` (including `/v1/`), then derives OpenAI-compatible (`.../v1`) and native listing (`.../api/v1/models`) endpoints.
- Restored bearer authorization for LM Studio model-list requests when configured, fixing secured-instance inventory regressions.
- Split provider-specific capability code into dedicated extensions (`+LMStudio`, `+OpenRouter`) and moved LM Studio setup tests into a dedicated test extension file.

## 2026-02-24 19:34 – Server-backed loopback endpoints use ws by default
- Updated server-backed endpoint normalization to persist `ws://` for `localhost` and `127.0.0.1`, while keeping `wss://` as default for non-loopback hosts.
- Added focused tests for scheme selection to cover localhost, loopback IPv4, and remote host inputs.

## 2026-02-24 12:06 – LM Studio URL normalization and setup ordering fixes
- Updated LM Studio default base URL to `http://localhost:1234` and moved `/v1` handling into runtime URL normalization.
- Normalized LM Studio endpoint resolution to add `/v1` only when path is empty, while preserving non-empty custom paths (including `/v1/...`) to avoid proxy/custom-route regressions.
- Added temporary LM Studio raw response logging middleware for `/chat/completions` decode-failure diagnostics and kept OpenRouter middleware behavior unchanged.
- Prioritized server-backed LLM provider ordering in setup lists so `Another Mac` appears first, while preserving alphabetical order for remaining providers.
- Added/updated focused tests for LM Studio base URL normalization and provider ordering behavior.

## 2026-02-24 00:03 – Ollama empty-content guard and assistant attachment UI completion
- Added Ollama `createResponse` empty-content guard aligned with other providers: responses with no text and no output images now fail explicitly instead of producing blank assistant messages.
- Completed assistant attachment UI rendering: `ChatMessageRowView` now shows `AttachmentStripView` for assistant messages with left alignment, and added regression coverage for preview-item resolution on assistant messages.
- Updated chat status indicator spacing in `ChatConversationStatusIndicator` (`.padding(.top, 8)`) and marked Phase 3 checklist items as completed in `docs/tasks/images-output-ollama.md`.

## 2026-02-23 23:24 – Ollama output images persistence and assistant attachment propagation
- Added Ollama `/api/chat` output image support end-to-end: decode `message.images`, persist binaries via attachment storage, and emit assistant events with `attachment_ids`.
- Updated assistant message persistence path so `attachment_ids` are stored in `MessageSnapshot` and propagated to realtime DTO payloads.
- Added rollback-safe output persistence to prevent orphaned attachment snapshots/files on partial failures, with targeted tests for capability output, inference persistence, and cleanup behavior.

## 2026-02-23 18:26 – About direct-download detection without StoreKit sign-in
- Removed StoreKit `AppTransaction.shared` usage from macOS About distribution detection to prevent Apple Account sign-in prompts when opening About in direct-download builds.
- Switched About distribution classification to local receipt-file presence check (`sandboxReceipt` / existing receipt / no receipt) with no StoreKit network/account interaction.

## 2026-02-23 18:07 – Archive completed task docs
- Moved completed task documents into `docs/tasks/done`: `images.md`, `images-drafts.md`, `images-inference.md`, `tempmessage-removal.md`, `wire-audio-suppression.md`.

## 2026-02-23 18:06 – Images Phase 9 final hardening closure
- Ran full `make test` for the images task scope and resolved two stale test expectations (`ChatRootFeatureDraftSessionTests+EditingFlow`, `ServerBackedWebSocketConnectionChunkingTests`) so the suite is green.
- Completed and checked Phase 9 items in `docs/tasks/images.md`, documenting that cleanup/orphan coverage is already provided by existing `ChatRootFeatureDraftSessionTests`.
- Updated `images.md` acceptance wording to match current contract: `conversationId` remains valid in `Attachment`, clamp-overflow cleanup is explicitly included, and task-source linkage is explicit across `images.md`, `images-inference.md`, and `images-drafts.md`.

## 2026-02-23 17:54 – Images Phase 8 unified binary-data intake
- Unified camera ingestion with picker/paste/drag-and-drop through the same binary-data payload path in attachment intake.
- Renamed provider-based intake payload to source-agnostic `binaryData` and aligned reducer/renderer/tests with the new naming.
- Kept unsupported-model intake alerts for `Copy/Paste` and `Drag & Drop`, with Phase 8 checklist fully completed in `docs/tasks/images.md`.

## 2026-02-23 17:30 – Images Phase 8 drag-and-drop and unsupported-model alert
- Added composer drag-and-drop attachment intake (macOS and iPad via SwiftUI drop handling) and routed dropped providers through the existing attachment intake flow.
- Unified provider-based intake handling for paste/drop in `ChatComposerTCARenderer`, preserving limits, skipped-item reporting, and existing draft mutation guards.
- Added a dedicated `AppErrorCode` for models that do not support image attachments and now show an explicit alert when users try `Copy/Paste` or drag-and-drop in that state.
- Extended attachment intake reducers/reports/tests with `dragAndDrop` source and delegate paths, and updated `docs/tasks/images.md` Phase 8 checkboxes.

## 2026-02-23 17:05 – Loop-back runtime-id task decomposition
- Added a new task document `docs/tasks/loopback-runtime-id.md` to migrate loop-back protection from setup-time heuristics to websocket runtime-id handshake validation.
- Captured phased checklist for runtime id contract, server-side reject behavior with `AppError`, client wiring, legacy guard removal, and test coverage.

## 2026-02-23 16:58 – iOS composer paste bridge and focus sync fixes
- Added a dedicated iOS composer `UITextView` bridge to support image/file paste intake via the shared attachment pipeline.
- Fixed iOS composer focus synchronization for send-driven dismiss and representable reuse:
  - explicit responder dismissal on send,
  - reliable `true -> false` first-responder transition handling,
  - coordinator parent refresh in `updateUIView` to prevent stale binding writes after view reuse.
- Updated About distribution detection on macOS to use `StoreKit.AppTransaction` (no receipt API), while preserving direct-download behavior by falling back to `direct` when verification is unavailable.
- Aligned `AGENTS.md` platform baseline sections to `macOS 15+ / iOS 18+`.

## 2026-02-23 16:06 – Composer paste flow and fixed payload limits
- Implemented macOS composer paste intake for images/files through the shared attachment pipeline, including focus/submit/reset/autogrow parity fixes in the text editor bridge.
- Fixed paste ingestion regressions: concrete pasted image types are now handled, non-image file URLs are filtered early, and intake short-circuits when attachment capacity is exhausted.
- Removed user-configurable realtime payload limit from server-backed setup/domain wiring and UI, switching to app-level limits from `AppEnvironment`.
- Set network payload limits to `16 MB` for client WS/REST and `20 MB` for local Vapor server endpoints; composer text limit is now `64_000` characters.

## 2026-02-23 11:11 – Toolbar spinner for sync and reconnect
- Added a left navigation toolbar spinner on chat main/detail surface that now covers both server sync in-flight state and reconnect state.
- Removed reconnect spinner rendering from `HealthCheckButton`; health-check button now always keeps the stethoscope icon.
- Added and checked a dedicated UX checkbox for the toolbar sync indicator in `docs/tasks/images-inference.md`.

## 2026-02-23 00:46 – Images Phase 7 status sync
- Marked Phase 7 (`Inference and server-backed parity`) as completed in `docs/tasks/images.md`.
- Updated `docs/tasks/images-inference.md` status to `завершено` to reflect completed checklist.

## 2026-02-23 00:40 – Split ServerBackedMessageFacet tests by scope
- Split `ServerBackedMessageFacetTests.swift` into focused files: `+Submission`, `+PromotionAndAttachments`, `+FailuresAndEvents`, and extracted shared fixtures/recorders into `+Support`.
- Renamed local support helpers with `ServerBackedFacet...` prefix to avoid cross-suite symbol collisions in the test target.
- Verified with targeted `xcodebuild test -only-testing:ValdisTests/ServerBackedMessageFacetTests` run (all passed).

## 2026-02-23 00:37 – Split LocalMessageFacet tests by scope
- Split `LocalMessageFacetTests.swift` into focused files: `+SubmitAndHistory`, `+StartResponse`, `+Cancellation`, and extracted shared fixtures/stubs into `+Support`.
- Renamed a local helper capability stub to avoid cross-suite symbol collision with `LlmSessionTests`.
- Verified with targeted `xcodebuild test -only-testing:ValdisTests/LocalMessageFacetTests` run (all passed).

## 2026-02-23 00:33 – Split RealtimeRoutes tests by scope
- Split `RealtimeRoutesTests.swift` into focused files: unit suite in `RealtimeRoutesTests.swift`, integration suite in `RealtimeRoutesIntegrationTests.swift`, and shared harnesses/stubs in `RealtimeRoutesTests+Support.swift`.
- Renamed a local support emitter type to avoid cross-suite test-target symbol collision after extraction.
- Verified with targeted `xcodebuild test -only-testing` runs for `RealtimeRoutesTests` and `RealtimeRoutesIntegrationTests` (all passed).

## 2026-02-23 00:29 – Split large chat/history test suites by scope
- Split `ChatRootFeatureDraftSessionTests.swift` into focused files (`+Attachments`, `+EditingFlow`, `+SendQueue`, `+ConversationLifecycle`) and kept a minimal base test class file.
- Split `HistoryClientStateTests.swift` into focused files (`+State`, `+SyncLifecycle`, `+AttachmentSync`, `+ReconnectAndCancellation`) and moved shared actors/transports into `+Support`.
- Split `ChatConversationFeatureHistoryTests+Resume.swift` into focused files (`+ResumeRetry`, `+ResumeExecution`, `+ResumeGuards`) and moved its sync-state stub into `+ResumeSupport` with a unique local type name to avoid cross-suite symbol collisions.
- Verified affected suites with targeted `xcodebuild test -only-testing` runs for `ChatRootFeatureDraftSessionTests`, `HistoryClientStateTests`, and `ChatConversationFeatureHistoryTests` (all passed).

## 2026-02-23 00:17 – Split CapabilitySessionRegistry tests by scope
- Split `CapabilitySessionRegistryTests.swift` into focused files by behavior area (`Selection`, `LlmLifecycle`, `Transport`, `Audio`, `Reconnect`) while keeping a minimal base test class file.
- Moved shared helpers/test doubles into `CapabilitySessionRegistryTests+Support.swift` and resolved local test-double naming collisions.
- Verified the split with `xcodebuild test -only-testing:ValdisTests/CapabilitySessionRegistryTests` (all tests passed).

## 2026-02-23 00:12 – Remaining images-inference regressions and overlap coverage
- Added overlap fail-path coverage in `ChatRootFeatureDraftSessionTests`:
  - `send` during intake with intake failure keeps queued attachments and transitions rebound send work to `readyToSubmit`,
  - multi-`SendWorkItem` + rebound intake jobs preserve per-item attachment ordering and avoid cross-mutation,
  - history-sync failure does not consume queued send cleanup or auto-delete queued attachments.
- Added server response gating regression in `ChatConversationFeatureHistoryTests`: failed `history sync` does not trigger hidden fallback (`submitItemsCreate`/`resumeResponse` stay uncalled).
- Added `HistoryClientStateTests` fail-path regressions for sync transaction gating:
  - preflight failure stops flow before `history.sync.request`,
  - upload failure stops flow before `history.sync.request` (no hidden fallback to inference path).
- Updated `docs/tasks/images-inference.md` to mark remaining Phase 5/6 checkboxes complete and refresh integration wording to split e2e coverage (transfer sync path + response resume path).

## 2026-02-22 22:29 – Attachment sync hardening and image payload pass-through
- Added attachment hydration on `conversation.item.updated` in `ServerBackedMessageFacet`, so updated `attachment_ids` trigger missing-binary rehydration the same way as create events.
- Hardened server attachment preflight in `RealtimeRoutes`:
  - candidate IDs are considered already synced only when the attachment snapshot belongs to the same `conversation_id`,
  - and when the binary file exists and is readable on disk.
- Updated image payload encoding (`.preferSourceMimeWithJpegFallback`) to pass through original bytes for supported source MIME types instead of always re-encoding.
- Extended encoder coverage to assert byte-preserving pass-through for supported MIME inputs.
- Fixed `HistoryClientStateTests.testSyncUploadsMissingAttachmentsBeforeHistorySyncRequest` setup to publish initial connected session state into the observed stream, preventing an indefinite wait in that test harness.

## 2026-02-22 20:58 – Exclude deleted messages from attachment preflight
- Fixed client attachment preflight candidate collection to skip deleted messages, preventing unnecessary `upload_attachment_ids` for already-removed binaries.
- Fixed server attachment preflight diff to skip deleted messages when building `download_attachment_ids`, so sync is not blocked by binaries that are no longer required.
- Added/updated `HistoryClientStateTests` coverage to assert deleted-message attachments are excluded from preflight candidates.

## 2026-02-22 20:34 – Composer attachment policy reactivity and modality diagnostics
- Updated chat composer attachment availability policy wiring to react immediately to LLM selection changes while reading support state from session inventory as the single source of truth.
- Added deterministic inventory fallback for single-model LLM sessions (e.g. Apple Foundation) to avoid stale/ambiguous attachment controls.
- Removed `CapabilityStoreDependency` usage from `ChatComposerTCARenderer` and switched to `@EnvironmentObject` store access to eliminate repeated `CapabilityStoreDependency is not configured` failures in logs/test contexts.
- Added structured OpenRouter modality diagnostics in model listing:
  - per-model `input_modalities` logging,
  - warning logs for token resolution failures,
  - warning logs for relaxed metadata fetch/decode failures,
  - warning logs for missing/empty `input_modalities`.
- Added/updated coverage in `ChatComposerViewTests` for reactive support resolution and single-model inventory fallback behavior.

## 2026-02-22 19:18 – Attachment upload conversation binding
- Extended attachment upload REST contract to include `conversation_id` in multipart payload (`conversation_id`, `attachment_id`, `file`).
- Wired `HistoryClient` upload path to pass `conversationID` for each uploaded attachment during preflight sync.
- Updated server ingest path to persist uploaded attachments with explicit `conversationId` from request, so Mac UI resolves previews in active conversation scope.
- Added strict conflict handling for retry/overwrite across conversations: server rejects upload when existing attachment belongs to another conversation.
- Updated coverage in `RealtimeRoutesTests` and `HistoryClientStateTests` for the new upload contract and conversation propagation.

## 2026-02-22 18:19 – WS AppError ingest from ErrorEvent
- Added stable-code parser `AppErrorCode(stableCode:)` to restore typed `AppErrorCode` from realtime payload metadata.
- Added `RealtimeErrorPayload.appError` ingest path that reconstructs `AppError` from `app_error_code`/`app_error_context` and preserves full machine-readable `details`.
- Wired chat reducer error handling (`.error`, `.responseFailed`) to store typed `presentedAppError` while keeping `presentedError` string in sync for current UI rendering.
- Added focused tests for WS AppError ingest and chat state propagation (`RealtimeErrorPayloadAppErrorIngestTests`, `ChatConversationFeatureErrorTests`).
- Marked the corresponding checkbox complete in `docs/tasks/images-inference.md`.

## 2026-02-22 14:35 – Single-path image context contract for server-backed inference
- Clarified Phase 3 contract in `docs/tasks/images-inference.md`: server-backed (`iPhone -> Mac`) inference does not build a separate image-context path.
- Fixed checklist wording to explicit single-path behavior: realtime `response.create` / `items.create` on Mac always execute via `LocalMessageFacet.startResponse`, so image context is assembled only by the local inference pipeline.

## 2026-02-22 14:20 – Attachment trigger policy for server-backed message events
- Enforced trigger policy for attachment sync paths:
  - `iPhone -> Mac` upload remains strictly inside submit/history-sync transaction (`preflight -> upload/download -> history.sync`),
  - `conversation.item.added` now runs hydration-check only (no upload side effects).
- Added attachment hydration flow to `ServerBackedMessageFacet` for `conversation.item.added`:
  - if local binary exists, no-op;
  - if binary missing/corrupt/unreadable, perform `Mac -> iPhone` rehydration download by `attachment_id`.
- Wired hydration dependencies in app composition (`AttachmentBinaryResolver.live`, `AttachmentDownloadClient.live`).
- Fixed ordering regression risk in promotion path by promoting durable message first and running hydration after promotion.
- Added focused tests for `conversation.item.added` hydration behavior:
  - downloads missing attachment binaries,
  - skips download when local binary already exists.
- Marked trigger-policy checkbox complete in `docs/tasks/images-inference.md`.

## 2026-02-22 13:00 – Server-backed response.create transaction gating after sync
- Implemented explicit submit/retry transaction intent in `ChatConversationFeature` for server-backed flow (`requestHistorySyncForResponseCreate`) so `response.create` starts only after successful `history.sync` completion.
- Added strict reducer gating: `response.create` is launched only when transactional intent is set; plain background/history sync no longer auto-starts inference.
- Preserved pending response intent across transient reconnect (`disconnected -> connected`) to avoid dropping staged sends before `_historySyncFinished(.success)`.
- Added and updated `ChatConversationFeature` tests for transactional gating, retry flow action sequencing, and reconnect regression coverage.
- Updated `docs/tasks/images-inference.md` Phase 3 checkboxes:
  - orchestration with strict order is completed;
  - stop-the-line gating (`preflight/upload/download/history` blocks `response.create` on fail) is completed.

## 2026-02-22 05:12 – Attachment download rehydration for server-backed sync
- Added server-backed attachment download endpoint on Mac: `GET /api/v1/attachments/:attachment_id/download` with existing realtime auth policy and binary payload response.
- Added `AttachmentDownloadClient` on iPhone side to fetch missing attachment binaries by `attachment_id`, persist files durably, and upsert `Attachment` snapshots for rehydration.
- Wired history sync transaction to execute `download_attachment_ids` phase after upload phase and before `history.sync.request`, with strict failure propagation.
- Fixed conversation binding for downloaded attachments: rehydrated snapshots now persist with current sync `conversationId` (not `uuid_null`).
- Added/updated tests for download payload route, history download-phase orchestration, and sync parameter propagation.
- Updated `docs/tasks/images-inference.md`:
  - marked Mac→iPhone attachment rehydration checkbox as completed;
  - simplified orchestration spec from explicit queue model to DB-diff replay (`single in-flight run + needsReplay`).

## 2026-02-22 03:12 – Attachment upload ingest flow for server-backed history sync
- Added server-backed attachment binary upload path over HTTP (`POST /api/v1/attachments/upload`) with auth reuse, multipart decode, and explicit upload acknowledgement payload by `attachment_id`.
- Implemented durable image ingest on Mac with upsert to existing `Attachment` entities, idempotent overwrite behavior on retries, and atomic promote of uploaded files into attachments storage.
- Wired history sync to execute upload preflight IDs before `history.sync.request`: resolve missing binaries, upload each payload, then continue message sync.
- Added end-to-end tests for upload-before-history behavior and ingest overwrite semantics, including root-safety regression for empty previous file path.
- Fixed upload URL construction for standard server-backed endpoints by using an absolute realtime route path (`/api/v1/attachments/upload`).

## 2026-02-22 01:08 – Server-backed attachments preflight over history cursor
- Added realtime preflight events for attachment sync diff: `attachment.sync.preflight.request` / `attachment.sync.preflight.response`, wired through `RealtimeEventType` and `RealtimeEventCodec`.
- Implemented server-side preflight handler in `RealtimeRoutes` that computes:
  - `upload_attachment_ids` as client candidates missing on Mac storage,
  - `download_attachment_ids` as server-side attachment IDs from message history strictly after the provided `HistorySyncCursor`, missing in client candidates.
- Updated history sync client flow to dispatch attachment preflight before `history.sync.request`, reusing the same message/history cursor and deriving candidate `attachment_ids` from the same post-cursor message slice.
- Added websocket structured logging for preflight request/response metadata and added coverage in `HistoryClientStateTests` for cursor-bound preflight dispatch.
- Marked completed Phase 3 checklist items in `docs/tasks/images-inference.md` for cursor reuse and bidirectional preflight endpoint.

## 2026-02-21 19:17 – Image input AppError mapping for local LLM inference
- Added new attachment AppError codes for image inference input failures: `missingImageInput`, `corruptImageInput`, and `unreadableImageInput` with user-facing summaries/recovery texts.
- Added `LlmImageInputAppErrorMapper` to map resolver/encoder failures (`AttachmentBinaryResolverError`, `AttachmentPayloadEncodingError`) into typed `AppError` and preserve machine-readable diagnostics in realtime `details`.
- Wired mapper into local LLM capability stream error payloads (OpenAI-compatible, Anthropic, Ollama) so image-input failures are surfaced with stable `app_error_code` and attachment-level metadata.
- Added focused tests in `LlmImageInputAppErrorMapperTests` and marked the corresponding checkbox complete in `docs/tasks/images-inference.md`.

## 2026-02-21 19:05 – LLM modality inventory wiring and post-selection refresh
- Added LLM modality metadata to model inventory (`supportedInputs.text`, `supportedInputs.image`) and threaded it through `LlmModel`, support cache snapshots, and `CapabilityInventoryItem` metadata.
- Implemented post-selection connected refresh for LLM sessions: when model selection changes within the same provider instance, registry re-runs model inventory handshake without reconnecting the session.
- Updated OpenAI-compatible model listing policy:
  - OpenRouter uses factual `architecture.input_modalities` from `/models`,
  - other OpenAI-compatible providers remain `unknown` for non-guaranteed modalities.
- Extended Ollama model listing to probe per-model capabilities via `/api/show` and map `vision` to image modality support while preserving text support semantics.
- Added and updated tests for modality mapping, inventory propagation, and post-selection refresh behavior in `CapabilitySessionRegistryTests`, `OpenAICompatibleLlmCapabilityImageContextTests`, and `OllamaLlmCapabilityTests`.

## 2026-02-21 11:38 – Structured logging for image inference path
- Added structured image-pipeline logging in local LLM capabilities (OpenAI-compatible, Anthropic, Ollama) across selection, resolve, encode, and provider-part assembly stages.
- Added consistent metadata for diagnostics in these stages: history chunk count, selected attachment count, resolved image/total counts, encoded image count, encoded MIME summary, and produced image part count.
- Added explicit error log on image payload assembly failure before request execution.
- Marked completed checklist item in `docs/tasks/images-inference.md` for structured logging in image inference path.

## 2026-02-21 10:50 – Local image payload preprocessing and tail-only multimodal context
- Implemented image payload preprocessing in `AttachmentPayloadEncoders` for local LLM capabilities:
  - decode + orientation handling + `sRGB` normalization,
  - deterministic downscale to max long edge `1280`,
  - provider-aware encoding policy:
    - OpenAI-compatible / Anthropic: keep supported source MIME as-is, fallback to `image/jpeg`,
    - Ollama: always encode as `image/jpeg`.
- Wired the encoder path into OpenAI-compatible, Anthropic, and Ollama capabilities so provider payloads use preprocessed binaries instead of raw resolver bytes.
- Fixed attachment-only user-turn payload assembly:
  - OpenAI-compatible / Anthropic now skip empty text blocks and keep image-only parts valid,
  - Ollama prompt builder now preserves image-only user messages.
- Enforced image-context selection in capability helpers as `user-tail only` with stop on first non-user and deterministic cap to last 10 attachment IDs.
- Added regression/unit coverage for:
  - image encoder policy (`as-is`, JPEG fallback, always-JPEG, 1280 resize),
  - image-only user turns in prompt builders,
  - tail-only + max-10 image attachment selection.

## 2026-02-20 17:29 – Image context policy wiring for local inference history
- Implemented image-context extraction in `LocalMessageFacet` from message history by policy:
  - trailing user-tail only (`stop` at first non-user message when scanning backwards),
  - deterministic order from owner `Message.attachmentIDs`,
  - deterministic trim to the last 10 attachments across the selected tail.
- Applied policy result directly to `InferenceRequest.history` so only selected attachments flow into local inference context.
- Added `LocalMessageFacetTests` coverage for:
  - tail-only/stop behavior (older user messages before assistant boundary are excluded),
  - max-10 deterministic trimming with stable per-message attachment ordering.
- Marked completed task checkbox in `docs/tasks/images-inference.md` for image context collection from history.

## 2026-02-19 23:28 – Setup footer layout fixes and chat status/list polish
- Fixed setup form section footers on macOS to keep semantic `footer:` placement while improving text behavior:
  - added explicit multiline/leading layout constraints to prevent truncation (`...`) and right-shifted appearance in grouped forms;
  - adjusted server footer content layout to avoid compression-prone text+icon horizontal packing.
- Kept footer semantics intact after review: no replacement of footers with standalone sections.
- Added a small visibility debounce for the chat retry placeholder (`Looks like I got interrupted. Retry?`) to avoid idle-state flicker.
- Added a macOS compatibility top inset for the first chat list row on macOS versions below 26, preserving current behavior on macOS 26+.

## 2026-02-19 20:02 – TempMessage removal completion: cursor diff, UI status, docs and regressions
- Completed durable-only history sync contract in code and docs: removed temp replay assumptions from `docs/architecture/history.md` and fixed sync semantics around cursor diff.
- Updated history outbound diff in `HistoryClientActor+Sync` to use `historySnapshots` so stale-cursor sync now includes soft-delete tombstones (`isDeleted = true`) and edited snapshots after cursor.
- Added `HistoryClientStateTests` regressions for:
  - stale cursor + edit at head + soft-delete tail
  - reconnect resend of everything after `lastSync`.
- Updated chat status indicator UX to distinguish active send vs sync-only state:
  - `Sending…` / `Reconnecting…` for submit/await-response
  - `Syncing…` for history sync without active send.
- Closed remaining checklist items in `docs/tasks/tempmessage-removal.md` (architecture/docs, UX status decisions, and missing regression cases).

## 2026-02-19 19:23 – Realtime dedup removal and server-backed submit naming cleanup
- Removed realtime request dedup logic from `RealtimeRoutes` (for `conversation.response.create`, `conversation.items.create`, and response start from `items.create`) to keep retry/reconnect behavior unblocked and explicit.
- Changed realtime semantics explicitly: repeated requests with the same `request_id` are now accepted and processed (no server-side dedup/drop behavior).
- Deleted `RealtimeRequestDedupCache` and adjusted `RealtimeRoutesTests` to assert duplicate requests are processed instead of dropped.
- Renamed server-backed client submit hook from `submit` to `submitItemsCreate` (`ServerBackedMessageFacetClient`) to reflect payload semantics and reduce confusion with the new history-first response flow.
- Kept the legacy `items.create + create_response` submit path available in code (`submitItemsCreate`) while the primary chat send flow remains history-sync-first and resumes generation via `conversation.response.create`.

## 2026-02-19 10:10 – SwiftData V2 recognition fix for staged migration
- Fixed staged migration startup crash (`NSCocoaErrorDomain 134504`) when opening stores created on `main` by freezing legacy schema models.
- Updated `AppSchemaV1`/`AppSchemaV2` to use schema-local `Message` and `TempMessage` definitions instead of runtime models that evolved in this branch.
- Kept current feature changes in `AppSchemaV3` without introducing an extra schema version.
- Replaced `TempConversation` deprecation attribute with a non-annotated legacy marker comment to avoid schema warnings while preserving intent.

## 2026-02-19 03:30 – Attachment conversation binding and draft-delete cleanup
- Added `conversationId` to attachment storage model/snapshots and propagated it through intake persistence.
- Added attachment reassignment on `activeConversationCreated`: draft/new-conversation attachment records are rebound from `uuid_null` to the created conversation id.
- Optimized chat attachment preview lookup in `ChatConversationTCARenderer` to load conversation-scoped attachments and resolve per-message previews from that set.
- Hardened chat-root cleanup on conversation deletion to remove draft/send-work attachment files tied to the deleted conversation.
- Extended draft-session tests with coverage for conversation-created attachment rebinding and conversation-deleted cleanup behavior.

## 2026-02-19 02:55 – Deletion cascade clients and conversation cleanup hardening
- Added dedicated deletion clients for conversation/message/attachment flows and wired them through app composition.
- Clarified deletion invariants in code paths:
  - point message deletion stays soft-delete;
  - conversation deletion performs durable message cleanup.
- Moved conversation-level message cleanup to a single transactional path in `MessageRepo` that removes message rows and their owned attachment rows together, then performs file cleanup.
- Updated local and server-backed conversation facets to use the unified deletion client flow.
- Added/updated tests around deletion wiring and message soft-delete behavior to keep cascade semantics covered.

## 2026-02-19 01:07 – Images inference transport direction and execution order
- Updated `docs/tasks/images-inference.md` with an explicit transport invariant: keep realtime events on WebSocket (`/api/v1/realtime`) and move image binary transfer for inference to dedicated Vapor REST routes (`/api/v1/...`).
- Added incremental execution order: prioritize local image inference scope first, then implement server-backed parity and iOS↔macOS sync.
- Added a concrete server-backed REST upload draft (`POST /api/v1/attachments/upload`) with multipart fields, idempotency key (`attachment_id`, `sha256`), conflict behavior, and response contract.
- Documented sync validation/error contract for upload (`size/hash` checks, partial transfer handling, nested `AppError` mapping, lifecycle-only cleanup policy).

## 2026-02-18 21:01 – Quick Look thumbnails, image subdirectory storage, and multimodal notes
- Replaced composer strip `AsyncImage` thumbnails with `AttachmentThumbnailView` based on `QuickLookThumbnailing`.
- Added image-first thumbnail strategy: `ImageIO` downsample is prioritized for `.image`, with Quick Look fallback and a safe placeholder on failure.
- Moved heavy thumbnail decode off the main actor while keeping UI state updates on the main actor.
- Updated preview sheet visuals: adaptive light/dark background and neutral gray close/error icon styling.
- Started storing newly ingested image attachments under `Application Support/Attachments/images` (relative paths now prefixed with `images/`), preparing directory layout for future attachment kinds.
- Added research note `docs/research/multimodal.md` (Ollama/OpenAI-compatible/Claude multimodal payload mapping overview).
- Added task breakdown `docs/tasks/images-inference.md` for upcoming image inference and iOS↔macOS sync work.

## 2026-02-18 18:23 – Intake overflow cleanup and safe preview mapping
- Fixed intake completion clamp path to clean up overflow attachments that were persisted before draft-level max-count enforcement, preventing orphaned files/rows.
- Made composer preview item mapping resilient to duplicate attachment IDs by replacing the trapping dictionary initializer with a non-trapping merge strategy.
- Added regression tests for both paths:
  - overflow cleanup after intake clamp
  - duplicate-ID preview mapping safety

## 2026-02-18 17:59 – Runtime memory policy preview checklist completion
- Confirmed preview flow does not keep raw image bytes in draft state.
- Kept draft/session state lightweight by storing attachment references only; preview assets continue to load from App Support file paths.
- Marked Phase 6 runtime memory policy preview checkbox as completed in `docs/tasks/images.md`.

## 2026-02-18 17:56 – Attachment preview polish and macOS window sizing cleanup
- Added tap-to-preview for composer attachment thumbnails with full-image modal preview.
- Improved preview UX: larger macOS preview layout, rounded image corners, dedicated close button, and `Open in Preview` action on macOS.
- Fixed iPhone strip interaction by prioritizing remove button hit area over preview tap.
- Fixed intake decode sizing edge case by setting `kCGImageSourceThumbnailMaxPixelSize = 2048`, preventing tiny embedded thumbnails from being persisted as originals.
- Refactored macOS app/settings window sizing to explicit `min + ideal` presets (and kept easy screenshot-size toggles in place).
- Marked Phase 6 `tap-to-preview` task checkbox as completed in `docs/tasks/images.md`.

## 2026-02-18 15:57 – Immediate attachment cleanup for empty unsent drafts
- Added immediate cleanup for `markedDeleted` attachments when a non-edit draft becomes empty (no text, no attachments), so files are deleted even if user never sends.
- Applied behavior both to brand-new conversation drafts and drafts in existing conversations (`new message` flow).
- Kept edit flow unchanged: edit drafts still follow edit lifecycle cleanup semantics.
- Updated draft-session tests to cover immediate cleanup on remove/clear for empty unsent drafts across both draft keys.

## 2026-02-18 15:43 – Composer intake progress indicator
- Added a compact circular progress indicator near attachment action buttons in composer while intake is in-flight.
- Kept indicator visibility strictly tied to `isAttachmentIntakeInFlight` so users get feedback during ingestion pauses.
- Added targeted composer view tests for progress visibility in both in-flight and idle states.

## 2026-02-18 15:18 – Composer strip remove action
- Added remove action for attachment thumbnails in composer strip (`xmark.circle.fill` in top-right overlay per item).
- Reworked preview rendering to keep attachment IDs alongside URLs so remove taps map to exact draft attachments.
- Wired remove taps through `conversation(.removeAttachment(id))`, preserving existing draft `mark deleted` semantics.
- Added renderer-level regression coverage to verify preview item ID/order mapping.
- Updated `docs/tasks/images.md` Phase 6 checklist:
  - marked `thumbnail strip UX: remove action/state` as completed
  - clarified error UX as alert-level
  - split/clarified strip UX subtasks (`preview`, `remove`, `tap-to-preview`).

## 2026-02-18 15:03 – Attachment cap hardening and intake alert centralization
- Enforced `ComposerDraft.maxAttachmentCount = 10` at business level (draft mutations + intake entry), so draft state cannot exceed the cap.
- Removed UI-side preview truncation and kept add-actions UX driven by remaining slots (hide add buttons at cap, picker limits based on free slots).
- Unified intake request entry (`requestIngest`) across gallery/camera/file flows and fixed edge cases for empty/overflow file-import batches.
- Centralized attachment user-facing errors via `AppError` + `AlertClient`:
  - cap overflow alert
  - gallery/file/camera intake skip/failure alerts (including “Some selected photos were skipped because they could not be processed.”)
- Added/updated regression tests for cap clamping, no-truncate preview resolution, and intake-skip alert behavior.

## 2026-02-18 13:25 – Composer attachment preview strip (phase 6 partial)
- Added horizontal attachment preview strip in composer (`ScrollView` + `HStack(spacing: 4)`) at the strip UX insertion point.
- Wired composer preview to draft attachment order via persisted attachment file paths (`originalRelativePath`).
- Kept scope intentionally minimal: preview-only, without remove/error states.
- Added Phase 6 checklist sub-item in `docs/tasks/images.md` for normalizer intake error handling in UX.

## 2026-02-18 12:54 – Edit attachment payload flow without transient reducer state
- Removed transient `pendingEditAttachmentIDs` state from `ChatConversationFeature`.
- Migrated edit submit/validation actions to carry attachment IDs in payloads (`submitEdit(text:attachmentIDs:)` and `_editValidated(text:attachmentIDs:)`).
- Updated composer edit submit wiring to pass current draft attachment IDs directly.
- Updated root/edit tests to assert the new payload-driven contract and removed expectations tied to the deleted transient field.

## 2026-02-18 12:42 – Image intake normalizer contract (phase 6 start)
- Updated attachment intake image processing to bake orientation, normalize into `sRGB`, and enforce limits (`maxLongEdge = 2048`, `maxMegapixels = 4`, `maxAspectRatio = 8:1`).
- Kept output codec policy aligned with task contract: PNG for alpha images, JPEG (`quality = 0.8`) for non-alpha.
- Marked Phase 6 checklist item complete in `docs/tasks/images.md`:
  - `Довести normalizer/encoder pipeline до финального контракта (orientation/sRGB/limits)`

## 2026-02-18 05:32 – Validation-time draft freeze and edit snapshot key fix
- Fixed edit submit snapshot sourcing in root reducer to always read the editing conversation draft (`editingMessage.conversationId`) instead of the active draft.
- Added validation-time draft mutation lock (`sendValidationState == .validating` or `editSubmissionPhase == .validating`) and enforced it in root reducer for text/attachment draft mutations.
- Disabled composer draft-mutating UI actions during validation (text input, attach actions, send buttons), while keeping non-send audio controls unaffected.
- Guarded async intake completion entry points (gallery/file/camera) against post-validation enqueue races.
- Added regression tests to assert draft mutation freeze during validation and correct edit snapshot/cleanup behavior after conversation switch.

## 2026-02-18 02:26 – Edit attachment persistence and schema consolidation
- Fixed edit flow to persist attachment IDs end-to-end (UI begin-edit payload, root snapshot, local/server-backed edit requests, realtime update event payload).
- Added compatibility decoding for `conversation.item.update.request` attachment IDs when older payloads omit the field.
- Updated local edit persistence to write attachment IDs alongside edited text.
- Expanded edit-related tests to assert attachment propagation and updated begin-edit action signatures.
- Removed redundant `AppSchemaV4` and `V3 -> V4` migration stage; schema chain is now `V1 -> V2 -> V3`.
- Updated legacy reset-history comment to remove outdated `V4` reference.

## 2026-02-18 02:08 – Switch-conversation edit/intake lifecycle coverage
- Added regression coverage for intake completion after conversation switch to ensure results apply to the initiating draft key.
- Confirmed cross-conversation edit submit/cancel routing invariants with targeted edit and draft-session tests.
- Marked Phase 5 checklist item complete in `docs/tasks/images.md`:
  - `Проверить сценарии switch conversation во время edit/intake`

## 2026-02-18 02:02 – Draft/edit cancel cleanup split
- Split attachment cleanup semantics for cancel paths in `ChatRootFeature`:
  - new draft cancel deletes all added attachments
  - edit cancel deletes only attachments outside the initial edit baseline
- Added targeted draft-session tests for both cancel flows, including `markedDeleted` coverage.
- Marked Phase 5 checklist items complete in `docs/tasks/images.md`:
  - `New draft cancel: delete all added`
  - `Edit cancel: delete only (current - initial)`

## 2026-02-18 01:46 – TempConversation runtime removal and migration-only fallback
- Removed runtime `TempConversation` paths from storage clients/facets/repos; durable `Conversation` is now the only conversation runtime source.
- Deleted `TempConversationRepo` and removed conversation-level temp-history API surface (`create/promote/delete/snapshot` for temp conversations).
- Simplified history sync mutations by dropping `promoteConversation` and keeping message-level temp promotion only.
- Kept `TempConversation` as migration-only model, marked deprecated, and removed `TempConversationSnapshot`.
- Added custom migration backfill/cleanup (`AppSchemaV2 -> AppSchemaV3`) to merge legacy `TempConversation` rows into durable conversations and delete temp rows.
- Kept legacy `resetHistory` cleanup for `TempConversation` as a safety guard while the model remains in schema.
- Updated affected tests and test storage schema to remove runtime dependence on `TempConversation`.

## 2026-02-18 01:08 – Cross-conversation edit lifecycle hardening
- Replaced edit submit in-flight booleans with `editSubmissionPhase` to keep edit enablement deterministic (`idle`/`validating`/`requestInFlight`).
- Fixed async edit validation handoff to dispatch by persisted `editingMessage` target, so edit submit is not dropped after conversation switch.
- Routed root `cancelEdit` cleanup to the original edit conversation draft key instead of `activeDraftKey`, preventing wrong-draft mutation/attachment cleanup.
- Added pencil indicator wiring for conversations containing the active edit target.
- Expanded reducer tests for cross-conversation edit submit/cancel races and draft isolation invariants.

## 2026-02-17 15:57 – Attachment ownership simplification and deletion invariant
- Replaced `DraftAttachment` naming with `Attachment` across model, storage client, repo, file cleanup, and related file names.
- Unified persisted ownership around `messageId` (`uuid_null` means draft) and removed separate owner-kind semantics.
- Removed `Attachment.orderIndex`; order is now owned by `ComposerDraft`/message-level refs instead of attachment rows.
- Enforced deletion invariant in chat root flows: no automatic attachment deletion on send/session/inference failures; deletion remains on explicit owner/user remove paths.
- Temporarily disabled message-edit entry in UI until attachment-aware edit flow is defined.

## 2026-02-17 07:35 – Move attachment intake orchestration to ChatRoot child reducer
- Added `ChatRootFeature.AttachmentIntakeFeature` as a shared child reducer for attachment picker presentation and intake in-flight lifecycle.
- Rewired `ChatComposerTCARenderer` to use separate stores: conversation state for draft/edit and root intake state for camera/gallery/file flows.
- Kept `ChatConversationFeature` focused on intake processing and draft persistence by removing picker/in-flight UI orchestration state/actions.
- Updated chat conversation tests accordingly and marked the Phase 2.5 orchestration checkbox in `docs/tasks/images.md`.

## 2026-02-16 22:44 – Prevent overlapping attachment intake
- Added `isAttachmentIntakeInFlight` to chat conversation state to serialize media intake operations.
- Blocked gallery/camera/file intake actions while an intake effect is running, preventing duplicate `orderIndex` assignment on overlapping imports.
- Disabled media action buttons in `ChatComposerView` during intake to keep UI behavior aligned with reducer guards.
- Added/updated chat conversation attachment tests for in-flight intake transitions and overlap rejection.

## 2026-02-16 22:31 – Conversation switch edit-cancel parity fixes
- Treated conversation switch as `cancelEdit` semantics so edit draft attachments are now restored/cleaned consistently instead of being dropped on direct state reset.
- Added shared reducer helper for edit-cancel attachment cleanup to keep `.cancelEdit` and `.setActiveConversation` behavior aligned.
- Cleared stale intake warnings after a fully successful attachment intake retry.
- Added regression tests for conversation-switch cleanup and stale error reset after successful intake.

## 2026-02-16 22:15 – Centralized draft attachment file cleanup
- Added a shared draft-attachment cleanup helper and routed storage deletion through a single `deleteManyWithFiles` path.
- Fixed edit cancel cleanup to remove attachments added during edit (not only backup refs), preventing orphaned rows/files.
- Removed premature draft clearing in validated edit flow so attachment cleanup can run on cancel path deterministically.
- Updated `--reset-history` cleanup to remove draft attachment files from `Application Support/Attachments` alongside SwiftData rows.

## 2026-02-16 22:05 – Edit cleanup and gallery skipped-count fixes
- Fixed edit completion cleanup: when canceling edit without draft restore, backup draft attachments are now hard-deleted from storage/files to avoid orphans.
- Fixed gallery ingestion reporting to preserve partial load failures (`skippedCount`) even when some selected photos load successfully.
- Unified gallery intake path by carrying pre-load skipped count through reducer and intake processing.
- Added regression tests for no-restore edit cleanup and gallery partial-failure warning behavior.

## 2026-02-16 21:51 – Attachment intake review follow-up
- Fixed async intake routing to apply completion into the initiating composer draft key instead of the current active draft.
- Added draft attachment cleanup on send so persisted rows/files are deleted when the draft is cleared.
- Added explicit gallery all-fail handling to surface a user-facing error when selected items cannot be loaded.
- Added regression tests for draft-key-bound intake completion and gallery all-fail error reporting.

## 2026-02-16 21:42 – Attachment intake phase 2 and review fixes
- Wired gallery, file importer, and iOS camera results into `ChatConversationFeature` intake actions.
- Added intake processing that decodes image payloads, writes attachment files to `Application Support/Attachments`, and persists `Attachment` rows while keeping only refs in draft state.
- Added user-facing images-only validation for file attach and partial-accept handling for mixed/invalid selections.
- Fixed draft attachment cleanup on remove/clear by deleting persisted rows and corresponding files to avoid orphans.
- Optimized draft attachment batch repo operations to avoid full-table fetch-and-filter scans.
- Added/updated chat conversation tests for intake and attachment draft flows, and marked Phase 2 checklist items complete.

## 2026-02-16 21:27 – Draft attachment persistence phase 1
- Added persisted `Attachment` model and repository scaffolding, including schema migration to `AppSchemaV3`.
- Extended composer drafts with attachment references and added reducer actions for add/remove/clear draft attachments.
- Updated edit draft backup/cancel invariants to preserve and restore draft attachments correctly.
- Added chat conversation edit tests for the new draft attachment contract.
- Marked Phase 1 checklist items as completed in `docs/tasks/images.md`.

## 2026-02-16 19:02 – Picker selection limits for image attachments
- Added gallery pre-selection cap via `PhotosPicker.maxSelectionCount`.
- Added file picker post-selection cap by trimming selected URLs to the configured attachment limit.
- Unified both flows under a shared attachment selection limit constant in composer renderer.

## 2026-02-16 18:33 – Composer draft model refactor
- Replaced string-only draft storage with `ComposerDraft` in `ChatConversationFeature` state while preserving current text behavior.
- Migrated edit draft backup from `String` to `ComposerDraft` to keep edit/cancel flow consistent with the new draft model.
- Updated chat conversation edit tests to validate the new draft type contract.

## 2026-02-16 15:31 – Chat control icon contrast hotfix
- Fixed icon contrast in light theme for chat control buttons by switching circular button defaults to theme-aware foreground colors.
- Kept key avatar-surface controls readable by explicitly preserving white icons where needed.
- Prepared release version bump to `1.2.3`.

## 2026-02-16 15:18 – Composer attachment icon contrast fix
- Updated `RectangleButtonStyle` icon color to `.primary` so media action icons stay visible in light theme.

## 2026-02-16 14:53 – Images task planning update
- Expanded `docs/tasks/images.md` from placeholder to an agreed plan with data model invariants for `Attachment`-only storage.
- Documented normalization and deletion contracts (`Message` soft delete + `Attachment` hard delete with cleanup guarantees).
- Switched implementation order to UI-first and fixed picker direction to modern APIs (`PhotosPicker` + `fileImporter`) without `PHPickerViewController`/`spatialMedia`.
- Added planning headers for limits research, server-backed sync, drag-and-drop, and copy/paste sources.

## 2026-02-16 01:32 – Image support research docs
- Added `docs/research/images.md` with provider/API image-input support matrix and Valdis integration notes.
- Added `docs/tasks/images.md` as a placeholder task linking to the research notes for later planning.

## 2026-02-16 01:32 – Responses research notes
- Added `docs/research/responses.md` with a provider status snapshot for Responses API adoption, current Valdis usage, and migration blockers.

## 2026-02-16 01:28 – LM Studio token label
- Renamed LM Studio setup secret field label from `Bearer (optional)` to `API Token (optional)` in OpenAI-compatible setup UI.

## 2026-02-14 21:17 – Gender-aware inference prompt
- Added voice-gender hint propagation from TTS selection through local/server-backed chat request paths into inference prompt assembly.
- Unified edit replay to use the same inference flow as normal sends and removed edit-specific `isEdit` request plumbing.
- Kept OpenRouter compatibility patch for successful responses missing `created`, and expanded tests for local facets, realtime routing, and prompt assembly behavior.

## 2026-02-14 17:02 – LM Studio openai-compatible support
- Added LM Studio as an OpenAI-compatible provider with default `http://localhost:1234/v1` seeding and setup visibility.
- Enabled LM Studio-specific editable base URL in setup, optional bearer auth, and footer guidance for local service startup.
- Updated capability/session auth behavior so LM Studio can run without credentials while other HTTP providers keep credential requirements.
- Added and updated tests for provider seeding, setup state handling, parsing behavior, and session skip rules.
- Updated App Store description copy to mention LM Studio as a local-first inference option.

## 2026-01-30 05:25 – Server-backed language and test updates
- Added `language_code` to server-backed inference events and centralized language fallback for Mac-hosted inference.
- Updated Whisper and installables tests to reflect current selection and provisioning behavior.
- Cleaned up setup error handling expectations and documentation copy.

## 2026-01-29 15:10 – Version bump
- Bumped marketing version to 1.1.4.

## 2026-01-23 14:05 – UI copy and tap target tweaks
- Improved onboarding clarity (payload size limits)
- Better tap targets for round controls
- About screen actions simplified

## 2026-01-22 05:13 – Autoplay skips summaries
- TTS autoplay now ignores summary checkpoints to avoid reading them aloud.

## 2026-01-22 01:08 – Ollama empty-state guidance
- Ollama setup empty state now links to the models library with starter model suggestions.
- Setup footnote help text aligns to leading for consistency.

## 2026-01-21 18:42 – Test target and audio restart updates
- Fix `make test` filtering to avoid empty `-only-testing` flags and allow comma-separated lists.
- Re-enable chat composer controls for pause/stop/edit/send actions.
- Update audio restart and overflow summarizer tests to match new behavior.

## 2026-01-20 20:02 – STT suppression routing
- Route input suppression through the STT capability session instead of the direct transcriber client.

## 2026-01-20 07:57 – Chat composer and mic availability tweaks
- Show a dedicated send button when text exists during recording, without hiding the mic toggle.
- Escape now stops active streaming when the composer is focused on macOS.
- iOS mic availability checks now use `AVAudioSession.isInputAvailable` for stability.

## 2026-01-20 06:22 – Shared mic availability polling
- Reused a single mic-availability polling task across subscribers while still delivering the latest status on subscribe.

## 2026-01-20 06:16 – Remove unused microphone disconnect error
- Dropped the unused LiveAudioStreamTranscriber microphone-disconnect error case and mapping.

## 2026-01-20 06:10 – STT microphone preflight removal
- Removed macOS STT preflight microphone availability check to rely on runtime audio input events.

## 2026-01-20 06:01 – Transcript redactions
- Added STT redaction pass to strip configured phrases (e.g., [BLANK_AUDIO]) before blacklist dropping.

## 2026-01-20 08:05 – Audio input availability coverage
- Added chat audio tests for microphone availability banner state, intent gating, and restart behavior.

## 2026-01-19 12:32 – Session policy tuning
- Reduced websocket reconnect delay and probe interval for faster iOS↔Mac recovery.
- Increased request timeout to 15s for large payloads.
- Shortened retry delay for conversation operations.

## 2026-01-19 11:55 – Chat audio lifecycle refinements
- Refined chat audio lifecycle states and UI wiring for starting/stopping, banner dismissal, and state flags.
- Preserve mic intent across disconnects by stopping only the active transcription and auto-restarting when input returns.
- App backgrounding no longer stops active recording, and mic-missing banner copy now prompts enabling a microphone.

## 2026-01-18 12:54 – Realtime block removal cleanup
- Removed realtime block tracking and alerts so transports retry without block gates.
- Updated STT installable test stub to create model folders for Whisper startup validation.
- Aligned chat audio tests with the new playback suppression flow.

## 2026-01-17 22:38 – Conversation facets and connectivity
- Added local conversation facet handling with realtime delete/update emission and streamlined realtime routes.
- Added reachability monitoring and persistent-session reconnects for server-backed providers.
- Renamed conversation soft-delete flag, merged temp conversations into the list, and added fallback titles.
- Refined setup/chat UI flows and added a debug log capture button.

## 2026-01-17 01:44 – Realtime session recovery tweaks
- LLM handshake failures in server-backed mode now tear down and retry the session after the reconnect delay.
- Session ensure now rechecks provider selection at the start/end and restarts when selection changes mid-flight.
- Server shutdown now closes active realtime sockets immediately and clears server-side connection state.
- Server-backed setup clarifies default port behavior (empty port uses scheme default).

## 2026-01-16 05:57 – New chat status banners
- New conversations now show audio/status banners (Listening/Thinking) without needing a persisted conversation.

## 2026-01-16 05:14 – TTS fallback removal
- TTS now requires an explicit voice ID; Apple TTS fails fast if the requested voice is missing or unavailable instead of falling back to a system default.
- Setup health and selection restoration no longer fall back to `resourceID` when voice params are missing, while first-time voice auto-select remains the only allowed auto choice.

## 2026-01-16 04:09 – Whisper transcript blacklist logging
- Whisper live transcription now drops blacklisted phrases and logs when a transcript is filtered without recording the text.

## 2026-01-16 01:28 – Chat audio UI wiring
- Chat audio banners now show a Listening status while recording, and mic icons pulse during active capture.
- Avatar surface cancel now stops STT recording and TTS playback without affecting inference, and camera/animation wiring cleanup continues.
- Added Makefile targets for running xcodebuild tests (plus swift test shortcut).

## 2026-01-15 13:02 – Avatar defaults and TTS selection stop
- Avatar loading spinner now centers while RealityKit content loads, and avatars carry per-asset default smile levels.
- Chat stops TTS playback and STT recording when the TTS voice selection changes.
- Removed missing Reality Composer asset reference for the black jacket avatar to keep packaging consistent.

## 2026-01-15 06:49 – Autoplay intent gating cleanup
- Autoplay now keys off avatar surface or mic intent in messages, removing the extra autoplay flag.
- STT suppression during TTS playback is now labeled explicitly to match behavior.
- Apple TTS pause wiring now owns its amplitude pump state in the capability layer.

## 2026-01-14 23:45 – Whisper init errors map to reinstall
- Whisper STT now maps WhisperKit initialization errors (e.g., MIL/CoreML load failures) to `modelNotInstalled`, letting the app clear a corrupted download and prompt a reinstall instead of surfacing a generic failure.
- Added a regression test covering the initialization error mapping and error payload.
- Chat audio fallback error now explicitly says the recording failed due to an unknown error when an unexpected exception slips past capability mapping.

## 2026-01-14 23:16 – Whisper distil models & guidance
- Whisper model list now keeps distil variants instead of filtering them out.
- Added an inline note under the model picker when a distil model is selected (English-only, ~6x faster, ~49% smaller, more accurate for English).
- Kept the STT section footer warning about model hallucinations so users can pick conservatively.

## 2026-01-14 19:30 – Chat composer drafts in TCA
- Moved chat composer drafts into `ChatConversationFeature` state/actions, removing the `ChatComposerDraftStore` environment object to avoid message list re-renders while typing.
- Preserved drafts on send/edit guardrails: drafts now clear only after provider readiness and successful validation, keeping user text when endpoints are missing or edits are rejected.
- Kept edit cancel/validation flows restoring prior drafts so rejected edits no longer wipe the composer.

## 2026-01-14 18:06 – Hybrid chat audio ownership
- Composer now runs hybrid typing + talking: waveform button starts/stops mic inline (shows stop badge while recording), send arrow returns when text exists, stop button cancels inference + TTS (speaker icon when only playback), audio status banners also surface in the messages view; avatar surface toggles only via the toolbar.
- ChatRoot now owns audio lifecycle: observes conversation state to autoplay the latest assistant reply on streaming→idle when voice is enabled or mic is recording, routes mic/stop taps to audio/speech features, pauses recording around TTS, and manages idle-timer baselines plus playback/recording stop on conversation change/app exit.
- Whisper STT resolves installable directories, maps tokenizer/mic/model errors cleanly, and clears missing-model payloads; TTS stops if the provider/voice selection changes and sanitizes punctuation/emoji before playback.
- Proactive summaries skip regeneration when the existing summary still fits after tail trimming, and summary engine selection now defaults to the active provider with an optional Apple override (docs updated).

## 2026-01-14 09:00 – Audio wake/paths fixes
- iOS audio UI now disables the idle timer only while recording or TTS is active (restores afterward), keeping the screen awake only when needed.
- STT/TTS actors explicitly deactivate `AVAudioSession` after stopping playback/recording to avoid stuck audio sessions.
- Installable resources store paths relative to App Support when possible, improving portability while preserving legacy absolute paths.

## 2026-01-13 23:14 – Audio session and UI polish
- Cleaned up audio session lifecycle with reset after stop and route change handling refinements.
- Added idle timer handling on iOS transcription flows plus structured logging for route changes and errors.
- Tweaked sizing/layout for chat audio UI elements to keep controls aligned.

## 2026-01-13 13:36 – Server password and conflict UX
- Added optional server password enforced on websocket auth (policy violation for missing/invalid token) with client-facing “password rejected” messaging and test coverage.
- Local server conflict handling now surfaces a failed status, auto-flips the toggle off, preserves the error until disable, and clears stale errors on successful reconnect.
- Server-backed setup/UI wired for password storage (Keychain), copy/generate UX only in server settings, and inline helper text on both server and provider forms.

## 2026-01-13 10:30 – isSending task closed
- Verified server-backed send pending flag flow against task checklist and moved `docs/tasks/is-sending.md` to done after confirming tests cover ack clearing, conversation switches, and new-conversation creation.

## 2026-01-13 10:05 – SettingsLink settings opener
- Switched macOS settings entry points (toolbar gear, health check CTA, programmatic LLM settings opens) to SwiftUI `SettingsLink`/`openSettings`, dropping unsupported AppKit selectors.
- Kept iOS settings flow via setup sheet and preserved setup step selection through `pendingStep` when opening specific tabs.

## 2026-01-12 18:17 – Server send pending flag
- Server-backed sends now track a single pending message ID and clear `isSending` only when the matching `conversation.item.created` arrives; conversation switches and send failures reset the pending flag.
- Added tests covering server echo clearing, conversation switching, and new-conversation creation to avoid “Sending…” stickiness on iOS.
- Documented the fix plan in `docs/tasks/is-sending.md` for follow-up visibility.

## 2026-01-12 17:53 – About in setup
- Added an About tab to the setup/settings tabs on iOS, reusing the shared About view with website/donate links.
- About info now loads asynchronously, shows the OS/device label, and copies that into the version/build text.
- Restored sandbox receipt detection on iOS release builds so TestFlight/ad-hoc installs label as Sandbox instead of App Store.

## 2026-01-08 18:05 – Chat error handling polish
- Server-backed send blocks with a clear Base URL error instead of hanging on “Sending…”.
- Chat errors now use localized descriptions (no raw enum cases), and the duplicate overlay banner is hidden to reduce noise.
- Added regression coverage for missing server-backed endpoints during send.

## 2026-01-08 00:45 – Prompt token terminology
- Renamed the “context budget” setting to “max prompt tokens” across params, setup reducers, UI sliders, and prompt assembly helpers (new `PromptTokensControl` view).
- Updated provider defaults/seeding, setup flows, and validation tests to use `maxPromptTokens` naming; overflow/error copy now references prompt token limits.
- Refreshed docs for OpenAI-compatible onboarding and output-token task notes to reflect the new prompt token terminology.

## 2026-01-07 23:20 – LLM max output tokens control
- Added `maxOutputTokens` to `LLMParams` with setup UI slider (250–5000, default 1000) alongside max prompt tokens, persisted per provider.
- OpenAI-compatible, Anthropic, and Ollama capabilities now send max output tokens (`max_completion_tokens`/`max_tokens`, `max_tokens`, `num_predict`) with fixed 5k caps instead of tying to prompt token limits.
- Selection bootstrapping seeds max output defaults; setup flows sanitize stored params, and tests cover the new slider plus Ollama payload.

## 2026-01-07 22:20 – LLM model inventory display names
- `listModels` now returns `LlmModel` (id + displayName) across all LLM capabilities; inventory and routing updated accordingly.
- OpenAI-compatible lists filter to `owned_by == "system"` for OpenAI kind and fetch relaxed provider `name` fields for display labels; Ollama display names include family/size/quantization details.
- Anthropic model list uses `/v1/models` with display names; tests updated and manifest restored to `Package.swift`.

## 2026-01-07 20:30 – Anthropic Claude provider
- Added Anthropic LLM provider defaults (base URL/models), seeding, and dedicated setup flow with Claude key link.
- New Anthropic capability wraps SwiftAnthropic Messages API with logging and model listing; factory/routes now handle the kind and skip missing credentials.
- Added coverage for Anthropic seeding/skip logic and updated OpenAI-compatible tests; all tests pass (3 Apple Intelligence skips).

## 2026-01-07 19:30 – DeepSeek OpenAI-compatible seed
- Added DeepSeek defaults (`openAICompatibleKind = "deepseek"`) with base URL, bearer auth, and automatic seeding alongside OpenAI/OpenRouter.
- OpenAI-compatible setup now picks base URLs via kind mapping and shows DeepSeek-specific footer copy; parsing options relax for any non-OpenAI kind.
- OpenAI-compatible client tolerates empty base paths (defaults to "/") and keeps relaxed parsing for future OpenAI-style providers; coverage added for seeding/parsing rules.

## 2026-01-07 18:50 – OpenAI-compatible docs & port fix
- Added `docs/new-openai-providers.md` describing how we seed OpenAI-compatible providers with full base URLs (path included) and bearer auth defaults.
- Dropped unused base path defaults in provider config and keep the stored base URL only.
- Preserved custom ports when building OpenAI-compatible clients so non-443 endpoints stay reachable.
- Tweaked Apple Intelligence unavailability copy (no trailing period) and kept tests aligned.

## 2026-01-07 16:30 – Setup tabs badges & Ollama options
- SetupTabsView now uses SwiftUI `Tab(title:systemImage:value:)` with conditional badge-based issue indicators and shared tab builder; onboarding keeps STT/TTS always valid despite snapshot churn.
- Removed unused SetupTabs preferredStep helper and rewrote tests to assert channel status mapping and reducer updates.
- Ollama chat requests stop sending `num_ctx` (only `num_keep` remains); test coverage adjusted.
- Apple Foundation capability tests now skip when Apple Intelligence is unavailable instead of failing the suite.

## 2026-01-07 02:40 – LLM setup UI + keyboard polish
- Unified LLM resource setup into a shared “Summon your llama” section with a reusable prompt token control and a provider-agnostic missing-model warning; server-backed payload limit now lives alongside model/memory instead of the provider form.
- OpenAI-compatible setup gains the prompt token slider; server-backed/initial setup footers and chevrons hide when the keyboard is shown; setup forms on iOS now allow interactive swipe-to-dismiss keyboard.
- Kept playful copy (“Poke”, llama status) while adding clearer token wording and consistent defaults (prompt tokens, payload limits).

## 2026-01-04 02:57 – Summary + tail alignment
- Stateful prompt assembly now always seeds Apple sessions with the last 100 chat messages (trimmed with the current user as anchor) alongside summary/safety, instead of dropping everything before the latest summary checkpoint.
- Stateless/stateful docs and prompt tests refreshed to lock in the “summary + anchored tail” contract and keep context consistent across overflows and resets.
- Apple LLM prompts now use an Apple-safe base instruction (no product persona) to avoid tripping safety guards while keeping language and brevity rules.
- Full test suite remains green after the prompt/tail updates.

## 2026-01-03 23:30 – Stateless/stateful prompt summary guard
- Stateless inference now always injects the latest summary checkpoint as system instructions and trims the chat tail (~25% window) with the current user turn as anchor, preventing context loss after restarts/provider switches.
- Stateful session creation now seeds Apple transcripts with a trimmed tail (up to 100 chat messages, ~25% window) anchored by the current user, while still sending that user turn separately to avoid duplication.
- Updated `docs/inference.md` and `docs/tasks/sensible-context.md` to document the summary+tail contract and the larger tail budget for stateful init.
- Conversation history fetch now supports tail-only loads (used for inference to avoid pulling full timelines) while keeping summary checkpoints in view.

## 2026-01-03 13:39 – Fix inference stop
- Stop now forces conversations out of `.streaming` after user cancel even if provider cancellation fails, keeping UI idle/error states consistent.
- Server-backed stop no longer no-ops after reconnect; falls back to blind cancel over transport when response tracking is missing, with structured logging.
- Full test suite runs green after the cancel changes; task `fix-inference-stop.md` moved to done.

## 2026-01-02 22:45 – Title regeneration cleanup
- Added `skipped` result to title generator with prechecks and server-backed failures emitted for in-flight/invalid requests (`conversation.title.regenerate.failed`).
- Chat list shows auto-dismissing bottom error banner for regen failures with spring animation and safe insets.
- Task `title-refactor.md` moved to done after wiring UI→facets and server route updates.

## 2026-01-02 08:23 – Inference docs and task closure
- Added `docs/inference.md` detailing entry points, runtime store, prompt assembly, proactive overflow, summary sources, and edit flow; clarified server-backed requests bypass the runner.
- Closed follow-up tasks: moved `foundation-models-followup.md` and `conversation-runtime-store.md` to done after aligning docs with current behavior.

## 2025-12-30 17:40 – Message kind propagation
- Threaded `Message.kind` through DTOs/events and local ingest so non-chat kinds (e.g., summary checkpoints) stay tagged end-to-end and UI filters them out.
- Temp→durable promotion now updates `kind` on existing records to avoid stale chat kinds leaking into the timeline.
- Prompt orchestrator voice-mode test adjusted for the new prompt copy to keep coverage green.

## 2025-12-29 22:42 – Apple stateful prompt/config fixes
- Made prompt config resolver provider-aware (Apple/Ollama) via `PromptConfigResolverFactory`, removing provider logic from `ValdisApp` wiring.
- Stateful inference refactor: split `InferenceRunner` into stateless/stateful/overflow paths, instructions now arrays, Apple Transcript helpers centralized; Apple stateful overflow retry via transcript + summary rebuild; runtime store holds opaque sessions only.
- Overflow retry now rebuilds Apple sessions with base system prompts (provider-aware) plus fresh summary, and stale cancellations no longer clobber active inference state.
- Apple stateful path now validates Apple Intelligence availability, accumulates streamed deltas, and builds stateful instructions/summary0 via the new assembler without storing checkpoints.
- Conversation runtime remains provider-agnostic; Apple capability no longer keeps per-conversation seq state (persisted ordering relies on timestamps).
- Summary init checkbox closed in the runtime task; summarizer creation now guarded on model availability.
- Apple stateful summarizer path is now testable (injectable summary generator) with coverage for initial summary0 building and empty-history skip.

## 2025-12-27 22:50 – Stateful runtime summary + reuse guardrails
- Added summary checkpoints to `ConversationRuntimeStore` and stateful prompt assembly in `InferenceRunner`, reusing Apple `LanguageModelSession` across turns without replaying history.
- Ensured inference runs register/cancel correctly with late-task guards, stateful prompts skip redundant orchestrator work, and summaries clear on conversation delete.
- Noted instruction static assumption and flagged instruction-refresh follow-up in backlog.

## 2025-12-27 20:14 – Rename inference runtime store
- Renamed `InferenceContextStore` to `ConversationRuntimeStore` across app/runtime/tests to reflect its per-conversation runtime role.

## 2025-12-27 16:35 – Apple Foundation chat sessions doc
- Added `docs/tasks/apple-sessions.md` outlining the shift from stateless prompt assembly to stateful `LanguageModelSession`-based chat with lazy session creation, summary-primed auto recreation on context overflow, and fallback notes.

## 2025-12-27 16:35 – Refactor backlog task
- Added `docs/tasks/refactor.md` to track removal of the `InferenceSessionsClient` layer in favour of direct `CapabilitySessionsClient` usage.

## 2025-12-27 13:45 – Focus composer on edit start
- Auto-focus the actual text editor when entering edit mode so the keyboard/cursor is ready immediately on iOS.

## 2025-12-27 13:34 – Onboarding setup step animation fix (iOS)
- Smooth step transitions by tracking the displayed setup step locally and updating the transition direction before swapping views, so forward slides go left and back slides go right during onboarding on iOS.

## 2025-12-27 13:15 – Onboarding setup navigation title (iOS)
- Wrapped InitialSetupView in a NavigationStack on iOS so setup step titles show in the navigation bar during onboarding.

## 2025-12-27 08:12 – Active chat cleared on delete
- Clear the active conversation and selection when the current chat is deleted, covering both local and server-backed deletions.

## 2025-12-27 07:55 – User message height reset on edit
- Reset user message height evaluation when the text changes so the expand/collapse button disappears after shortening long edits.

## 2025-12-27 02:24 – Chat edit flow tests
- Added server-backed and local edit flow coverage plus provider-change failure handling tests for chat message edits.

## 2025-12-27 00:40 – Edit cancel & soft-delete fix
- Renamed message deletion flag to `isSoftDeleted` to avoid SwiftData `isDeleted` shadowing and ensured edits cancel any in-flight inference before mutating messages.

## 2025-12-26 22:18 – Edit deletion ordering fix
- Soft-deleting on edit now walks the ordered timeline and only marks messages after the edited one, instead of applying to all or relying on unstable IDs.

## 2025-12-26 22:57 – Render/debug logging
- Added render-time logging of chat messages and deletion logging to help trace edit flows.

## 2025-12-26 23:13 – Edit deletion fetch fix
- Deletion after edit now scans all conversation messages (sorted) to ensure the reference and tail are processed, even if prior filters hid them.

## 2025-12-26 21:50 – Cleanup legacy state
- Removed legacy “sending” state, stopped carrying error type in idle/streaming, and defaulted unknown states to idle.

## 2025-12-26 21:47 – Typed conversation errors
- Conversation error state now carries an enum (`unfinishedResponse`, `cancelled`, `failed`) with UI text mapped per type; removed string normalization.

## 2025-12-26 21:20 – Exit edit on inference start
- Local edits now kick off inference asynchronously and exit edit mode immediately; failures still surface via errors.

## 2025-12-26 21:12 – Server edits via local facet
- Server-side `conversation.item.update.request` now delegates to `LocalMessageFacet.edit`, removing duplicated mutation logic.

## 2025-12-26 21:06 – Local edit via facet
- Local user-message edits now run through `LocalMessageFacet` (emitting message updates), removing UI-side mutations and redundant guards.

## 2025-12-26 20:49 – Edit error visibility
- Local edit now reports missing message/provider issues instead of silently stalling, improving feedback when inference cannot start.

## 2025-12-26 20:45 – Chat ordering by creation
- UI and local deletion logic now rely on creation order (not last update) when presenting messages and determining which messages to hide/delete after edits.

## 2025-12-26 20:34 – Edit submission feedback
- Edit submit now clears the draft immediately and surfaces provider/model errors instead of failing silently during server-backed edits.

## 2025-12-26 14:55 – Temp model access cleanup
- Dropped public access modifiers from temp models and snapshots.

## 2025-12-26 14:49 – Model metadata defaults
- Added `metadataJSON` defaults to all SwiftData `@Model` types.

## 2025-12-26 14:38 – Fix speech pause test
- Removed the unnecessary action-skip in the non-audio TTS-start test.

## 2025-12-26 14:29 – macOS LLM bootstrap default
- Default LLM selection on macOS now picks Ollama instead of Apple Foundation.
- Updated Apple Foundation LLM task notes to match the new default.

## 2025-12-25 19:15 – Chat transcript dedupe scope
- Reset duplicate-transcript memory only on conversation changes.

## 2025-12-25 19:11 – Chat transcript dedupe
- Suppressed consecutive duplicate Whisper transcripts in chat audio handling.

## 2025-12-25 19:07 – Whisper ignored phrase
- Ignored the Whisper subtitle watermark phrase “Субтитры сделал DimaTorzok”.

## 2025-12-25 18:58 – Avatar mouth sensitivity remap
- Remapped mouth speak sensitivity around 0.5 so 0.4/0.6 RMS widen to 0.2/0.8 at sensitivity 0.2.

## 2025-12-25 18:50 – Avatar mouth open sensitivity
- Added a dedicated speak-mouth sensitivity multiplier (default 0.2) for speak blendshapes.

## 2025-12-25 18:33 – Avatar teeth multiplier
- Added a dedicated teeth multiplier for mouth blendshapes (default 1.0).

## 2025-12-25 18:26 – Avatar speak scaling
- Reduced mouth opening by applying a 0.5 multiplier to speak blend levels.

## 2025-12-25 18:19 – Avatar speak level logging
- Added debug logging for avatar speak level updates with sampling.

## 2025-12-25 17:53 – Avatar lip smoothing tweak
- Reduced avatar lip smoothing to make mouth movement more responsive.

## 2025-12-25 17:07 – LLM glue orchestration done
- Marked the LLM glue orchestration task complete and moved it to done.

## 2025-12-25 16:50 – Swift tools version bump
- Bumped swift-tools-version to 6.2 for macOS/iOS 26 platform declarations.

## 2025-12-25 16:43 – LLM glue cancellation handling
- Treat cancelled glue streams as cancellations instead of generic failures.

## 2025-12-25 16:33 – Ollama glue builder wiring
- Routed Ollama completions through the shared event stream builder and response collector.

## 2025-12-25 12:23 – LLM glue response collector
- Added a shared response result collector and wired Apple Foundation to use it.

## 2025-12-25 12:19 – LLM glue event stream builder
- Added a shared response event stream builder and moved Apple Foundation stream orchestration onto it.

## 2025-12-25 11:57 – Move Apple Foundation task to done
- Archived the Apple Foundation LLM task in done.

## 2025-12-25 11:56 – Apple Intelligence test copy
- Align Apple Intelligence availability copy in tests with user-facing message.

## 2025-12-25 11:48 – Apple LLM test coverage

- Added Apple selection/inference session tests, a LocalMessageFacet Apple happy-path test, and updated the task context/checklist.

## 2025-12-25 11:32 – Apple LLM bootstrap checklist update

- Updated the Apple Intelligence bootstrap task wording and marked it complete.

## 2025-12-25 11:02 – New chat draft cleanup

- Clear the new-conversation draft after the first message is accepted.

## 2025-12-25 10:42 – Apple Intelligence availability copy

- Simplified Apple Foundation availability errors to a single “enable Apple Intelligence” message.

## 2025-12-25 10:35 – LLM default selection by platform

- Default LLM selection now picks Apple Foundation on macOS and server-backed on iOS.

## 2025-12-25 10:25 – Apple LLM task progress

- Marked the Apple Foundation setup/selection UX checklist item as done.

## 2025-12-25 10:03 – Apple LLM footer per platform

- Split Apple LLM footer copy for macOS vs iOS.

## 2025-12-25 10:03 – Apple LLM footer copy tweak

- Clarified the Apple LLM footer to mention Ollama on this device or another Mac.

## 2025-12-25 10:02 – Apple LLM fixed params + footer

- Persist the fixed Apple context length (3900), hide its UI control, and update the Apple LLM footer guidance copy.

## 2025-12-25 09:49 – Apple LLM context policy tweak

- Set Apple’s fixed context window to 3900 and stop persisting context length in Apple provider params.

## 2025-12-25 09:43 – Apple LLM fixed context window

- Removed Apple LLM context length control, enforced a fixed 4096 window, and ignored stored context token overrides.

## 2025-12-25 09:25 – Apple LLM token logging

- Count and log Apple Foundation prompt tokens using the shared tokenizer.

## 2025-12-25 09:18 – Apple LLM context token log

- Log the LLM params context window token value before building Apple Foundation prompts.

## 2025-12-25 09:06 – Apple LLM prompt message count

- Log the post-trim prompt message count for Apple Foundation completions.

## 2025-12-25 09:00 – Apple LLM language validation toggle

- Disabled Apple Foundation language validation while keeping the check available for later re-enable.

## 2025-12-25 08:50 – Apple LLM language guard

- Validate Apple Foundation language support during handshake, log supported languages/locale on failure, and surface the error in the Apple LLM configuration section.

## 2025-12-25 08:32 – Apple LLM context defaults

- Re-enabled context window controls for Apple on-device LLM and seeded default context limits during bootstrap.

## 2025-12-25 08:26 – Apple Intelligence gating

- Surface Apple Intelligence disabled as a session failure, show guidance text, and provide a link to System Settings.

## 2025-12-25 08:16 – LLM provider label tweak

- On macOS, show the server-backed LLM provider as “Another Mac”.

## 2025-12-25 08:14 – Bootstrap provider selection fix

- Fixed async provider creation in selection bootstrapper to avoid Swift concurrency compile errors.

## 2025-12-25 08:11 – LLM provider labels

- Updated LLM provider picker labels to show “Your Mac” and “Apple on-device”.

## 2025-12-25 08:09 – Provider bootstrap on macOS

- Include the server-backed LLM provider in macOS bootstrapping so it appears for existing users.

## 2025-12-25 07:58 – Provider bootstrap refresh

- Ensure missing provider instances are created during selection bootstrap so new providers show up for existing users.

## 2025-12-25 07:44 – Apple Foundation LLM setup UX

- Updated LLM setup flow to recognize Apple providers and display Apple-friendly model selection copy without context controls.

## 2025-12-25 07:22 – Apple Foundation LLM tests

- Added unit coverage for Apple Foundation LLM model listing, empty prompt failure, and pre-start cancellation.
- Marked `streamResponseEvents` helpers as private/escaping to satisfy Swift 6 build rules.

## 2025-12-25 04:17 – Apple Foundation model inventory

- Added Apple Foundation model inventory defaults and display names for LLM selection refresh.

## 2025-12-25 04:00 – Apple Foundation LLM wiring

- Wired the Apple Foundation LLM capability into `LlmCapabilityFactory` and marked the task checkbox.

## 2025-12-25 03:51 – Apple Foundation task progress

- Marked the Apple Foundation LLM capability checkbox as done and linked the glue follow-up task.

## 2025-12-25 03:50 – LLM glue task moved to active

- Moved the LLM glue orchestration task from backlog into `docs/tasks` for immediate follow-up.

## 2025-12-25 03:50 – LLM glue refactor task

- Added a backlog task to extract shared LLM orchestration glue without integrating LangGraph yet.

## 2025-12-25 03:39 – Apple Foundation LLM capability

- Added `AppleFoundationLlmCapability` with Foundation Models streaming, prompt orchestration, and cancellation/error handling.

## 2025-12-25 03:11 – Apple Foundation docs page

- Added `docs/apple-foundation.md` with official links, examples, and WWDC references.

## 2025-12-25 03:10 – Apple Foundation docs references

- Added Foundation Models documentation and example links to the Apple Foundation LLM task.

## 2025-12-25 02:49 – Apple Foundation default gating

- Clarified that Apple Foundation LLM becomes the default only when Apple Intelligence is enabled; otherwise fall back to Ollama.

## 2025-12-25 02:42 – Raise OS minimums for Foundation Models

- Updated docs to target macOS 26 / iOS 26 minimums and note Apple Foundation LLM as the default provider when Apple Intelligence is enabled.

## 2025-12-25 02:34 – Apple Foundation LLM task

- Added a backlog task for Apple Foundation LLM provider support.

## 2025-12-25 02:08 – Message origin tracking

- Added message origin storage for user messages to distinguish typed text from STT input.

## 2025-12-25 01:52 – Cancelled response copy

- Updated chat conversation cancellation status text to read "Response was cancelled".

## 2025-12-25 01:34 – Whisper transcript filtering moved

- Moved service-phrase filtering into Whisper transcription so filtered text never leaves the capability.
- Added Whisper capability coverage for bracketed notes and single-sentence ellipsis cases.

## 2025-12-25 00:57 – Whisper service phrase filtering

- Ignored bracketed transcripts and single-sentence ellipsis endings before audio chat submission.
- Added chat audio transcript filtering coverage for bracketed and ellipsis cases.

## 2025-12-25 00:47 – Whisper ignore rules updated

- уточнил критерии игнора для расшифровок Whisper: скобочные пометки и однофразные сообщения с многоточием.

## 2025-12-25 00:25 – Task completion updates

- Marked avatar TTS gender and stop inference controls tasks as complete and moved them into done.

## 2025-12-24 19:02 – Realtime cancel request

- Added `conversation.response.cancel` websocket request to stop server-backed inference by conversation ID.
- Routed cancel requests on the Mac host to `LocalMessageFacet.cancelActiveInference`.

## 2025-12-24 16:40 – Stop inference controls

- Added stop buttons in text/audio chat, wiring inference cancellation and audio TTS shutdown.

## 2025-12-24 15:57 – TTS voice change avatar refresh

- Subscribe to TTS voice changes and update the avatar selection via AvatarControl randomization.

## 2025-12-24 11:51 – Important TODO tasks

- Added tasks for inference stop controls in text/audio modes and Whisper service-phrase filtering.

## 2025-12-24 08:16 – AvatarGender moved to domain

- Moved `AvatarGender` into domain types for reuse across components.

## 2025-12-24 08:09 – Avatar TTS gender task

- Added a task describing how to derive avatar gender from the selected TTS voice inventory metadata.

## 2025-12-24 07:52 – Avatar blendshape exact matching

- Removed lowercasing in avatar blendshape lookups so names match case exactly; updated defaults and tests accordingly.

## 2025-12-24 07:49 – Avatar shape key comments

- Documented the mouth shape key mapping for the avatar blend profile defaults.

## 2025-12-24 07:48 – Avatar smoothing factor inversion

- Inverted the smoothing formula so a 0 factor yields the sharpest response and higher values smooth more.

## 2025-12-24 07:45 – Avatar lip smoothing factor

- Increased the speak smoothing factor to 0.8 for faster, less damped mouth updates.

## 2025-12-24 06:48 – Avatar lip smoothing fix

- Close the mouth immediately when amplitude hits zero and lighten the smoothing factor so speech motion stays visible.

## 2025-12-24 06:33 – Avatar lip smoothing

- Added a light smoothing pass to the avatar speak level so mouth blendshapes update less abruptly.

## 2025-12-24 06:31 – Avatar teeth default weights

- Restored teeth blendshape keys in the default avatar profile at 0.3 intensity for mouth open/smile.

## 2025-12-24 06:11 – Avatar mouth shapes exclude teeth

- Dropped the teeth blendshape keys from the default avatar blend profile so mouth tests only drive head meshes.

## 2025-12-23 14:32 – User message height toggle

- Collapse user messages by default when their initial height exceeds 400 pt, show the toggle only in that case, and stretch the toggle button across the bubble width.

## 2025-12-23 13:35 – STT model change resets recording

- Clear Whisper STT’s active transcription state when ending a recording so switching the transcription model while recording no longer triggers “Recording already in progress” errors.

## 2025-12-23 13:08 – SwiftPM tests skip Reality content

- Removed the ValdisRealityContent package from the SwiftPM manifest and gate the avatar RealityKit view behind the existing `SWIFTPM` flag so `swift test` no longer builds RealityKit assets or hits duplicate resource errors.

## 2025-12-23 12:55 – Audio session validity task

- Added a backlog task to route microphone taps into capability settings when TTS/STT/LLM sessions are invalid so the user can fix setup before audio mode starts.

## 2025-12-23 12:49 – Avatar TTS amplitude hookup

- Added an RMS amplitude stream to `TextToSpeechClient` (with Apple TTS pumping normalized samples during playback) and a runtime effect to expose it for lip sync.
- ChatSpeechFeature now subscribes to amplitude on TTS start, resets it on stop, and surfaces `currentAmplitude` to the audio UI.
- Chat audio UI binds `currentAmplitude` into `AvatarView` to drive mouth blendshapes without on-appear background tasks; added coverage for amplitude updates and cancellation.

## 2025-12-23 12:35 – AvatarControl TTS amplitude task

- Added a backlog task detailing how to source RMS amplitude from the shared TTS client stream and hook it into AvatarControl lip sync with start/stop-bound subscriptions and tests.

## 2025-12-23 10:51 – Avatar control task archived

- Moved `docs/tasks/avatar-control.md` into the done folder to reflect task completion.

## 2025-12-23 10:16 – Avatar gender-based picker

- Added an `AvatarGender` catalog with gender-keyed avatar lists (including unknown) and random selection helpers.
- `AvatarView` now accepts optional gender/avatar overrides and picks a random avatar from the matching pool, respecting explicit avatar names and falling back to unknown only when nothing is provided.

## 2025-12-23 01:59 – Avatar control surface

- Implemented the Avatar control surface (protocol + blendshape profile) with speak/smile aggregation, animation selection, and a TCA-friendly client/injection path in AvatarView.
- Bundled RealityKit assets into the ValdisRealityContent package so `Bundle.module` resolves under SwiftPM and added AvatarBlendProfile unit tests; documented the control task with future camera hooks in `docs/tasks/avatar-control.md`.

## 2025-12-22 20:06 – Avatar camera framing fix

- Raised the virtual camera distance multiplier so the computed fit keeps avatars fully in frame instead of clipping taller models.

## 2025-12-19 07:45 – Avatar preview from Reality Composer Pro

- Hooked the ValdisRealityContent package into the SwiftPM target and load the new “f asian nice dress animated” asset in AvatarView with a simple SceneKit viewer.
- Added an isolated SwiftUI preview so the avatar can be inspected directly from Xcode without other feature dependencies.
- AvatarView now shows and logs the Reality content bundle inventory to help confirm available asset names.

## 2025-12-11 00:17 – Document iOS 26 minimum

- Updated AGENTS.md and docs/codestyle.md to call out iOS 26 as the platform baseline alongside macOS 26.

## 2025-12-09 04:34 – Message token validation before send

- User messages are now validated against the model’s context window (including system prompts) before staging; oversize messages stay in the composer with an inline error instead of creating temp entries.
- The chat composer only clears drafts after validation succeeds, so rejected inputs remain editable.
- Added a shared token-counting dependency to reuse the existing tokenizer outside the prompt orchestrator.

## 2025-12-08 21:46 – Token-based prompt trimming

- Dropped the `maxContextMessages` knob; Ollama now relies solely on the context window setting.
- Prompt orchestrator counts tokens (system + trailing prompt + history) and keeps only the newest messages that fit `maxPromptTokens`, passing the same window to `num_keep`.
- Refreshed prompt orchestrator tests for the new trimming rules and parameter shape.
- Default Ollama selections now fall back to an 8192 token window (in `ProviderDefaults`) so fresh installs and legacy params don’t disable trimming.

## 2025-12-06 20:15 – Local conversation delete

- Client-authority conversation deletes now drop local conversations and messages immediately instead of routing no-op requests through the facet.
- Added regression coverage to ensure local deletes bypass the facet while clearing stored history.

## 2025-12-05 23:14 – Vapor websocket frame limits task done

- Marked the Vapor websocket frame-limit task complete now that `conversation.items.create` chunking shipped and archived the doc under `docs/tasks/done/vapor-limits.md`.
- No code changes; just checklist and task move.

## 2025-12-05 18:02 – Conversation.items chunking

- conversation.items.create payloads are now chunked on the client when they exceed the negotiated realtime limit, with single oversized items failing fast instead of sending an over-limit frame.
- RealtimeRoutes buffers chunked conversation.items.create frames, reassembles the full request, and only starts ingestion/response once the final chunk arrives.
- Added regression coverage for the new chunker and chunked ingestion flow.

## 2025-12-05 05:46 – Hard realtime chunk limits

- History sync chunker now enforces that every chunk stays within the configured payload limit; if a single message cannot fit, the whole request fails before sending rather than partially streaming oversized chunks.
- Outbound chunking precomputes sizes once and returns either a full set of in-limit envelopes or throws, so no websocket writes occur on overflow.
- Server conversation-list chunker on the realtime route now applies the same hard-cap rule and throws when a single conversation payload exceeds the limit instead of emitting an oversized response.
- Server-side history response chunker enforces the same invariant: each emitted history chunk fits the negotiated limit, and an oversized single message now fails the sync before any response is sent.
- Added regression tests covering oversized single-message failures and verifying each produced chunk respects the limit.

## 2025-12-05 04:18 – Realtime alert follows capability sessions

- `CapabilitySessionRegistry` now drives the realtime block registry: whenever the active LLM provider changes (or is cleared), the registry pushes that snapshot into `RealtimeBlocksRegistry`, and only then are payload-limit alerts dismissed.
- Automatic reconnects no longer clear blocks, so repeated syncs stay paused until the user actually switches providers or installs a new configuration.

## 2025-12-05 03:28 – Local rename before server command

- Chat list rename now updates the local conversation store immediately so offline edits reflect in the UI before a server-backed session is available.
- After the local rename succeeds or fails, the existing server-backed rename command still fires unchanged, ensuring conversation.updated events continue to drive the final state.
- Added regression tests to cover local + remote rename sequencing and normalization of empty titles.

## 2025-12-05 01:35 – Realtime payload alert

- Server-backed websocket blocks now record payload size/limit and close-code context, triggering an alert when a message-too-big disconnect occurs.
- The alert copy calls out the realtime payload limit and includes an “Open LLM settings” action that jumps to the payload slider.
- Setup presentation accepts a pending step so the alert’s button can land directly on the LLM tab.

## 2025-12-05 00:54 – Server-backed payload limit fixes

- Hydrating server-backed setup now treats missing/legacy payload limits as the max default instead of clamping them down to the minimum slider value.
- Vapor websocket `maxFrameSize` now matches the 900 KiB payload ceiling, so the raised slider headroom is actually usable.
- Legacy payload limits are clamped into the 100–900 KiB slider range on hydrate so out-of-range configs stop persisting invalid caps.

## 2025-12-05 00:23 – Server-backed payload limit slider

- Introduced `maxPayloadSizeBytes`/`minPayloadSizeBytes` defaults (900 KiB / 100 KiB), applied the ceiling to the Vapor websocket upgrader, and seeded new server-backed providers with the max cap.
- Server-backed setup now exposes a lazy payload-limit slider (100–900 KiB) that only commits on release, with tests updated to match and the task checklist marked complete.

## 2025-12-04 21:48 – Implement and test failure blocks first (at current frame limits) to validate disconnect handling.

- Added a realtime block registry with pending send tracking in the server-backed websocket transport so disconnects after history/list/items requests suppress further sends until the provider snapshot changes.
- History sync, chat list refresh, and server-backed message submission now consult and clear the shared block client, with new tests covering pending tracking, block recording, and snapshot-based unblocking.

## 2025-12-04 19:33 – Realtime payload redaction

- Redacted websocket logging for conversation request/response events (`conversation.items.*`, `conversation.response.*`) while still reporting payload size and metadata, so user text never appears in logs.

## 2025-12-04 19:28 – Realtime payload size logging

- Client websocket outbound logs now include event type and encoded payload size for every realtime envelope, covering redacted and non-UTF8 cases.

## 2025-12-04 19:21 – Realtime chunk size logging

- History sync and conversation list responses now log encoded payload sizes and the payload limit used for chunking, helping trace websocket `messageTooLarge` closures back to oversized frames.

## 2025-12-04 13:31 – Unfinished LocalMessageFacet streaming

- Archived the unfinished local streaming backlog task into `docs/tasks/done/unfinished-local-streaming.md` since server-backed autoresume already uses `conversation.response.create` and local streams wait for manual retry after restart.

## 2025-12-04 12:24 – Archive audio pause/resume test plan

- Moved the end-to-end smoke item into `docs/tasks/backlog/end-to-end-tests.md` to collect the epic work.
- Archived the completed pause/resume `docs/tasks/test-plan.md` under `docs/tasks/done/`.

## 2025-12-04 11:39 – ChatAudio pause/resume tests

- Added ChatAudioFeature reducer tests for pause/resume and stop flows, ensured STT pause/resume calls fire only when recording, and cleared the paused flag on stop; marked the checklist items complete.

## 2025-12-04 11:28 – CapabilitySessionRegistry STT pause/resume

- Added a registry integration test ensuring `withSttSession` pause/resume keeps the STT connection alive without recreating the capability and confirmed the checklist item.

## 2025-12-04 11:22 – SttSession pause/resume tests

- Added SttSession unit coverage to ensure pause/resume only forwards for the active transcription and mismatched IDs surface `.transcriptionNotFound`.

## 2025-12-04 11:10 – Whisper pause/resume tests

- Added Whisper STT pause/resume coverage (including post-resume event flow), surfaced `.transcriptionNotFound` on unknown IDs, and marked the test plan checklist as completed for that section.

## 2025-12-04 10:38 – Unit test fixes

- Reaffirmed local chat behavior by skipping temp-history flush for local providers and aligning reducer/tests (plus storage stubs) with the no-sync path.
- Hardened server-backed message facet tests to wait for recorded inference commands, removing parallel-run flakiness.

## 2025-12-04 09:38 – Archive new-flush task

- Moved `docs/tasks/new-flush.md` into `docs/tasks/done/` to mark the checklist complete.

## 2025-12-04 03:26 – Local provider message path

- Local chats now persist user messages to durable storage and invoke the local facet directly (skipping temp-history flush) so local providers no longer drop user sends.

## 2025-12-04 02:57 – SwiftData-only flush completion

- Chat conversation flow now flushes solely from SwiftData temp history (no in-memory buffer), history sync promotes temps that were durably synced without realtime events, retry/resume/cancel pathways trigger flush from storage, and tests/docs were updated to match.

## 2025-12-03 23:28 – Pending history uploads

- History sync now includes unacknowledged temp messages in outgoing requests so offline user posts are pushed to the server on reconnect; added a regression test to capture the pending payload.

## 2025-12-03 22:31 – Chat composer text length clamp

- Chat composer TextEditor now trims user input to 64 KiB of UTF-8 data so prompts stay under the realtime chunk ceiling while keeping the cursor at the end, and the task doc is archived under `docs/tasks/done/`.

## 2025-12-03 22:14 – Archive STT autosubmit task

- Moved `docs/tasks/stt-autosubmit.md` into `docs/tasks/done/` now that the autosubmit checklist is complete.

## 2025-12-03 21:45 – STT autosubmit guardrails

- Chat audio now arms a 60-second timer while recording; if a user speaks without pausing past that limit we auto-submit the current transcript, end the stream, and immediately restart listening so dictation stays chunked without extra taps.

## 2025-12-03 21:39 – Archive chunking tasks

- Moved `docs/tasks/realtime-chunking.md` and `docs/tasks/capability-router-chunks.md` into `docs/tasks/done/` now that both are complete, and refreshed changelog links to point at the archived paths.

## 2025-12-03 21:34 – Server-backed setup tests

- Aligned `ServerBackedSetupFeatureTests` with the provider payload-limit default so `loadInitial` hydrates the expected KiB value and the suite passes again.

## 2025-12-03 21:27 – Server-backed payload defaults

- Server-backed setup hydrates the payload limit from the default 900 KiB ceiling and provider params now default to that limit, bringing the setup tests back to green and keeping chunking enabled for new instances.

## 2025-12-03 19:31 – Offline list gating

- `ChatListFeature` now short-circuits list refreshes when the active provider isn’t server-backed, so offline/local sessions stop raising pending IDs, spinners, or extra DB reads; reducer tests were updated and a new case guards the offline path.
- Documentation now spells out that “do not create new entities if you can reuse the old ones” refers to avoiding duplicate types/behaviors, not preserving legacy data.
- Server-backed sessions now skip the list pipeline entirely when disconnected, preventing loading spinners or pending request state while offline.

## 2025-12-03 18:05 – Chat list streaming resets

- `ChatListFeature` now treats transport list responses as finalized payloads; the reducer no longer tracks `hasMore`, local fallbacks import snapshots directly, and remote failures emit `.listError` so pending requests clear when the websocket send fails.
- Updated `ChatRootFeature` wiring plus the chat list test suite to reflect the non-streaming reducer contract and added coverage for the remote failure path; streaming chunk aggregation stays on the transport layer only.

## 2025-12-03 17:20 – Server-backed setup tests

- Updated `ServerBackedSetupFeatureTests` to expect the hydrated payload limit in KiB so they align with the newly persisted payload defaults and the suite passes again after the payload limit feature shipped.

## 2025-12-03 06:47 – Per-provider payload limits

- Introduced `ProviderInstanceParams` so each provider stores an opaque, Codable params payload; server-backed entries now persist their realtime payload ceiling there and scope retries/chunking via the provider snapshot rather than a global setting.
- `ServerBackedSetupFeature`/view expose the payload limit in KiB, persist edits through the new params channel, and hydrate the setup form from existing provider data; a new regression test (`ServerBackedSetupFeatureTests.testSubmitPersistsPayloadLimit`) verifies the value is saved.
- History sync and chat list flows now resolve the payload limit from the selected provider snapshot, keeping chunking consistent per instance; guidance copy points users to the provider setup flow when retries fail.

## 2025-12-03 03:37 – Manual retry UX

- `HistoryClient` now exposes a manual retry path so blocked histories can be unblocked once; `ChatConversationFeature` tracks when transport failures occur and surfaces a dedicated retry banner/error message that instructs users to lower the realtime payload limit in Settings if retries keep failing.
- `ChatListFeature` gained manual retry state plus UI affordance so transport blocks can be cleared explicitly, and repeat disconnects during a manual attempt now yield the same Settings guidance instead of silently re-blocking.
- Added reducer/UI tests covering both retry flows to lock in the new banner/button behavior, and updated `docs/tasks/done/realtime-chunking.md` effectively by completing the “Manual retry UX” requirement via this patch.

## 2025-12-03 02:42 – Realtime chunk negotiation

- `HistorySyncRequestEvent` and `ConversationListRequestEvent` now ship the client’s payload ceiling, and chat list refresher passes the configured limit so every realtime request reuses the same SessionPolicy cap.
- `RealtimeRoutes.handleHistorySyncRequest` bounds outbound frames via the new `HistorySyncResponseChunker`, and conversation list handlers honor the per-request ceiling; new unit coverage exercises the chunker while history sync state tests assert the negotiated limit travels over the wire.
- Checked off “Chunk negotiation” in `docs/tasks/done/realtime-chunking.md`, keeping the live checklist accurate.

## 2025-12-02 22:00 – History sync chunking

- `HistoryClientActor.executeSync` now slices outbound `history.sync.request` payloads into byte-limited chunks (900 KiB ceiling from `SessionPolicy`), advancing the cursor per response and only attaching the `ConversationSnapshot` to the first frame so later websocket frames remain small.
- Added `SessionPolicy.realtimePayloadLimitBytes` (default 900 KiB) and chunk-measurement helpers so tests can dial the ceiling; `HistoryClientStateTests` gained coverage proving oversized histories emit multiple requests and that only the first chunk carries the snapshot.
- Each `history.sync.response` now triggers a follow-up request until the remote backlog is drained, keeping cursor advancement in lock-step with the chunked responses and reusing the same per-chunk timeout so multi-frame downloads complete within a single sync pass.
- `RealtimeRoutes.handleConversationListRequest` streams `conversation.list.response` payloads in byte-limited chunks (defaulting to the same 900 KiB ceiling), tagging each frame with `has_more` so `ChatListFeature` keeps the pending request open until the final page; new chunker unit tests plus reducer coverage verify partial lists import immediately while subsequent frames continue loading.
- Disconnect guardrails: when a history sync sees `RealtimeSessionEvent.disconnected` we mark that conversation as blocked until the next handshake (surfaced via the new `.blocked` pipeline phase), and chat list refreshes now block while the websocket is down so repeated loads don’t hammer the transport after DERP closes the socket.

## 2025-12-02 03:35 – Server setup feature

- Introduced `ServerSetupFeature` with dedicated dependencies (`AppSettings`, realtime store) so server toggles/port edits flow through a reducer instead of the `RealtimeServerConnectionContext` observable; added focused tests for persistence, retries, and input filtering.
- `ServerSetupView`, `SetupTabsView`, `InitialSetupView`, and `RootView` now use the shared server setup store, while `ValdisApp` wires it into both onboarding and the Settings window alongside the background `RealtimeServerFeature` store.
- `RealtimeServerFeature` owns its connection status (`ConnectionViewState`) and emits actions directly within its effects, so the deleted `RealtimeServerConnectionClient` is no longer needed and connection UI simply scopes the store state.

## 2025-12-02 03:08 – Realtime server port dedup

- RealtimeServerFeature now ignores settings snapshots that match the currently executing or queued connection mode, so editing the port in ServerSetupView no longer restarts the transition stack for every persistence write.
- Added regression tests for duplicate snapshots across active and pending transitions to lock in the quieter logging behavior.

## 2025-12-01 07:40 – Archive model unloading task

- Moved `docs/tasks/model-unloading.md` into `docs/tasks/done/` so the active checklist now only contains unfinished work, aligning it with the already-completed Ollama lifecycle hooks.
- Updated this changelog entry’s reference to point at `docs/tasks/done/model-unloading.md` so previous notes stay accurate.

## 2025-12-01 07:37 – Archive title + Ollama load tasks

- Moved `docs/tasks/title-generation.md` and `docs/tasks/ollama-model-load.md` into `docs/tasks/done/…` now that the features shipped, keeping the active tasks list limited to pending work.
- Updated existing references (the changelog itself and `docs/tasks/done/model-unloading.md`) to point at the done-paths so links keep working.

## 2025-12-01 05:47 – Voice prompts honor audio mode

- Renamed `ChatAudioInteraction` → `ChatInteractionMode`, moved the binding into `ChatRootFeature`, and let `ChatConversationFeature` observe the current mode via a new `.setPromptMode` action so there’s a single source of truth.
- Voice submissions now consult the live interaction mode when enqueueing/flush/retry/resume, and a fresh regression test proves `.voice` reaches `LocalMessageFacet` without caching per-message prompt modes.
- Realtime requests (`conversation.items.create` / `conversation.response.create`) accept an optional `prompt_mode`; `RealtimeRoutes` threads it through so iPhone audio requests no longer fall back to the Mac’s local mode.
- Audio replies no longer forbid emojis at the prompt level; instead, the speech pipeline strips them right before invoking TTS so the transcript still shows them while playback remains clean.

## 2025-12-01 05:23 – Title regeneration limits clarified

- Updated `docs/tasks/done/title-generation.md` to state that manual “Update title with AI” requests are serialized across conversations (global disable) to keep the single-host Ollama instance from handling multiple concurrent generations.

## 2025-12-01 03:53 – Drop redundant prompt field

- Removed the `prompt` string from `InferenceRequest`/`LlmInferenceRequest` and stopped `InferenceRunner` from synthesizing fake `conversation.items.create` payloads — prompt envelopes + DB history now drive every provider path and empty submissions are no longer blocked.
- Local/ServerBacked facets, `ConversationTitleGenerator`, and `OllamaLlmCapability` were updated to rely solely on history/items; the websocket capability still forwards the original `items` array while local inference just sends the envelope.
- Test harnesses echo from the envelope’s user chunks/history instead of a prompt field, so realtime + capability tests keep covering the pipeline without the deprecated property.
- `PromptOrchestrator` now injects the `.title` template as a trailing user chunk rather than a system prompt, `ConversationTitleGenerator` no longer fabricates snapshots, and `num_keep` padding only kicks in when the tokenizer reports non-zero tokens (a dynamic +64 headroom instead of a constant offset).
- Manual “Update title with AI” actions keep their disabled state until the generator actually finishes (the client now awaits task completion), and empty LLM responses simply exit without extra logs or UI churn.

## 2025-12-01 02:45 – Chat titles: manual trigger & logging

- `ConversationTitleGenerator` now ships as a dependency: `InferenceRunner` triggers it automatically on `.idle`, `ChatListFeature` can trigger a forced run via the new context-menu action (“Update title with AI”) and keeps the button disabled while a generation is running.
- Introduced `ConversationTitleGeneratorClient` so reducers can request forced runs without reaching into actors directly, plus new tests covering the enqueue/dequeue logic.
- Added raw JSON logging to `OllamaLlmCapability` so every `/api/chat` call prints the outgoing request and incoming response when `Logger` is in debug mode.

## 2025-12-01 01:53 – Automatic chat title generation

- Added `ConversationTitleGenerator`, triggered from `InferenceRunner` after each assistant reply. It inspects idle conversations with both user/assistant messages, runs the `.title` prompt through the existing `PromptOrchestrator`, and renames the chat once the LLM responds — broadcasting the usual `conversation.updated` event.
- `ValdisApp` now wires the generator into the shared inference stack, and a regression test (`ConversationTitleGeneratorTests`) covers the happy path so future changes don’t break the rename flow.

## 2025-12-01 01:19 – Title generation plan

- Added `docs/tasks/done/title-generation.md`, outlining the auto-title requirements (idle chats with both roles, prompt orchestration in `.title` mode, rename via conversation commands) and the proposed `ConversationTitleGenerator` actor plus integration points.

## 2025-12-01 01:15 – Ollama unload lifecycle

- `CapabilitySessionRegistry` now schedules Ollama model unloads whenever the `.llm` selection switches models/providers, logging success/failure, emitting `provider.model.lifecycle` realtime events, and forwarding the hook through `LlmCapability` / `LlmSession`.
- Added realtime + registry tests to prove the unload request fires in the background and clients see the lifecycle notifications.

## 2025-11-30 23:07 – Prompt orchestrator task archived

- Relocated the completed prompt orchestrator checklist into `docs/tasks/done/prompt-orchestrator.md` so the active tasks folder only lists pending work.
- Updated earlier changelog entries to reference the new done-path, keeping historical links accurate.

## 2025-11-30 21:39 – PromptEnvelope contract documented

- Documented the PromptOrchestrator → PromptEnvelope hand-off in `docs/architecture/inference.md`, spelling out that every inference path (local UI + server-backed) assembles the envelope once in `InferenceRunner` and that capability adapters never rebuild prompts on their own.
- Marked the corresponding migration checkbox in `docs/tasks/done/prompt-orchestrator.md` and updated the earlier changelog entry to reflect that `OllamaPromptBuilder` no longer provides a legacy history fallback.

## 2025-11-30 21:05 – PromptMode flows through inference requests

- Threaded `PromptMode` through `LocalMessageRequest` → `InferenceRequest` → `LlmInferenceRequest` (and the server-backed submissions/resume path) so both local and realtime flows tell `PromptOrchestrator` which template to use; added a regression test that verifies `.voice` requests stay tagged all the way to `InferenceRunner`.
- `InferenceRunner` dropped the ad-hoc mode resolver, uses the request’s `promptMode`, and still logs the assembled prompt metadata (system chunks + user/assistant count) for every inference.

## 2025-11-30 19:55 – Prompt orchestrator drives Ollama payloads

- `InferenceRunner` now resolves the current app language, builds a `PromptEnvelope` via `PromptOrchestrator`, stores it on `LlmInferenceRequest`, and logs the resulting system/history counts before dispatching the command.
- `OllamaPromptBuilder` accepts `PromptEnvelope`s directly, and `OllamaLlmCapability` consumes the envelope to send proper `{role, content}` pairs plus `options.num_keep`.
- `ValdisApp` wires the live `PromptTemplateClient` into a shared `PromptOrchestrator`, providing the config/language closures that `InferenceRunner` uses for Ollama requests.

## 2025-11-30 18:40 – Prompt orchestrator scaffolding

- Introduced `PromptOrchestratorConfig` and `PromptOrchestrator` (with dependency plumbing) so we can assemble `PromptEnvelope`s with system prompts, trimmed history, and precalculated `num_keep` tokens before capability-specific mapping.

## 2025-11-30 18:30 – Setup deep dive doc renamed

- Renamed `docs/architecture/new-setup.md` to `docs/architecture/setup-deep-dive.md`, updating its heading so the filename reflects that it is a deep dive companion to `setup.md`.
- Updated every internal link (architecture topic map plus prior changelog references) to the new filename so existing breadcrumbs stay valid.

## 2025-11-30 07:42 – Prompt template client added

- Added `PromptTemplateClient` with the documented global/text/voice/title prompts, exposed it via `DependencyValues`, and wired it through `AppDependencies` so future orchestrator work can resolve the templates by language.
- Split the client API into dedicated `textPrompt` / `voicePrompt` / `titlePrompt` accessors so future reducers don’t have to switch on `PromptMode` themselves.

## 2025-11-30 07:32 – Prompt orchestrator checklist updated

- Converted sections 1–4 of `docs/tasks/done/prompt-orchestrator.md` into checkbox tasks, marking the existing base-contract types as complete and leaving the orchestrator/integration/test work unchecked for visibility.

## 2025-11-30 05:05 – Setup docs refreshed

- Confirmed the `docs/tasks/setup.md` plan is complete (SetupAggregator drives readiness, SetupValidity/SetupSessions are gone) and left it in place as the historical record.
- Turned `docs/architecture.md` into a short topic map that just links to the scoped notes, then rewrote `docs/architecture/setup.md` / `docs/architecture/setup-deep-dive.md` to house the actual SetupAggregator pipeline details.
- Expanded `docs/architecture/inference.md` and `docs/architecture/history.md` with a “server-backed” primer so the remote iPhone → Mac realtime path (inference and history sync through `RealtimeRoutes` → `LocalMessageFacet`/`HistoryPipeline`) is the headline scenario.

## 2025-11-30 05:01 – Remove ChatCoordinator task archived

- Verified `docs/tasks/remove-chat-coordinator.md` captured the finished plan and relocated it into `docs/tasks/done` to mark the migration instructions as complete.

## 2025-11-30 02:15 – ChatClient retired; server facet drives inference

- Deleted `ChatClient`/`ChatCoordinator` and rewired `ServerBackedMessageFacet` to resolve `SessionState` via `InferenceSessionsClient` before calling `runInference`/`resumeInference`, so server-backed flows now mirror the local facet.
- Updated `ChatConversationFeature`/ChatRoot reducers (and their tests) to stop depending on `\.chat`, relying solely on the local/server facets for submissions, retries, and connection gating.
- Adjusted docs (`AGENTS.md`, `docs/codestyle.md`, `docs/architecture/inference.md`, `docs/architecture/cancel-active.md`, `docs/architecture.md`) to describe the new dependency surface and transient-error handling via `InferenceSessionsError`.

## 2025-11-30 01:37 – Remove ChatCoordinator plan captured

- Added `docs/tasks/remove-chat-coordinator.md` documenting why `ChatCoordinator`/`ChatClient` are now redundant (loopback guard ensures server-backed providers run only when the local realtime server is off) and outlining the steps to route server-backed inference directly through the existing facets.

## 2025-11-30 00:25 – Prompt guard removed from ChatCoordinator

- Dropped the unused `composePrompt` helper and empty-prompt cancellation guard; `ChatCoordinator` now forwards the latest user text directly since the UI already trims/filters empty messages.

## 2025-11-30 00:19 – Prompt orchestrator task drafted

- Added `docs/tasks/done/prompt-orchestrator.md` outlining the unified PromptOrchestrator plan with references to `docs/tasks/prompts.md` and concrete integration steps for Ollama/local inference.

## 2025-11-30 00:09 – Prompt mode combos documented

- `docs/tasks/prompts.md` теперь описывает точные комбинации системных сообщений для текстового, голосового и title режимов и фиксирует, что будущий `USER_CUSTOM_PROMPT` хранится в `LLMParams`, но пока пуст.

## 2025-11-27 21:52 – Whisper silence gate lengthened

- `LiveAudioStreamTranscriber` now waits ~1.2 s of silence before auto-flushing a chunk (was 0.5 s), so auto-submit doesn’t fire mid-thought.
- Updated Whisper architecture notes and the whisper-kit docset to reflect the longer pause window.

## 2025-11-27 18:31 – ChatRootFeature speech pause/resume guards

- ChatRootFeature now checks the audio pause flag before routing TTS events to ChatAudioFeature, and the new split ChatRootFeature test suite covers pause/resume wiring between speech and audio reducers.

## 2025-11-27 04:13 – STT pauses during TTS playback

- `LiveAudioStreamTranscriber`/`WhisperTranscriberClient` gained pause/resume hooks, which `WhisperSttCapability` now exposes via `pauseTranscribe`/`resumeTranscribe`.
- `ChatSpeechFeature` actions trigger ChatAudioFeature to pause STT whenever TTS starts speaking and resume once playback stops/fails, keeping Whisper from transcribing the assistant’s voice; the audio UI reuses the speech status to hide the “thinking” banner while TTS is active.

## 2025-11-27 02:51 – Chat audio status banner

- Replaced the transcript/error mini-feed in ChatAvatarSurfaceView with a single centered status banner (ultra-thin material) that shows “Waiting for speech…”, “Valdis is thinking…”, preparation progress, or TTS/LLM errors depending on the current audio/conversation state.
- The audio renderer now hides the banner while Valdis is speaking, feeds the conversation state instead of message snapshots, and keeps STT errors + initialization inside the same banner.

## 2025-11-27 02:31 – Chat audio stacked banners

- ChatAvatarSurfaceRenderer now pulls the active conversation’s durable + temp messages so the audio UI can mirror the latest assistant replies alongside the user transcript.
- ChatAvatarSurfaceView renders up to two stacked banners (user, assistant, or error) near the mic controls, automatically pushing older entries up and keeping the placeholder when nothing has been said yet.

## 2025-11-27 02:21 – Chat audio banners unified

- Extracted the conversation error banner into `ChatBannerView` and kept ChatConversationView rendering errors through the shared component.
- ChatAvatarSurfaceView now surfaces both transcription text (ultra-thin material banner) and errors (red banner) right above the controls instead of a centered overlay.

## 2025-11-27 01:15 – TTS stops on context changes

- Switching between text/audio chat modes now clears the playback key via `.speech(.stop)`, so audio replies halt as soon as the user leaves audio mode.
- Changing the active conversation likewise stops any ongoing TTS playback, preventing a previous thread’s response from continuing in the background.

## 2025-11-26 20:48 – Chat audio autoplay follows conversation state

- Removed the `.responseCompleted` trigger so chat speech no longer depends on realtime transport availability.
- `ChatAvatarSurfaceRenderer` now watches the active conversation’s state and asks `ChatRootFeature` to auto-play when `.streaming` returns to `.idle`, covering both local and server-backed replies in audio mode.
- Introduced a shared `PlaybackKey` so both auto- and manual TTS playback run through the same path; the UI now tracks the active message via that key instead of a bespoke flag.

## 2025-11-26 00:51 – Setup test suite alignment

- Updated setup-related tests to mirror the current AppSettings-driven language flow, covering TTS selection, Whisper selection, and tabs logic from SetupAggregator snapshots.
- Dropped the obsolete `SetupSessionsClientTests` file and refreshed Whisper STT capability tests so they no longer assume `STTParams.languageCode`.
- `xcodebuild -scheme ValdisTests test` now runs clean locally, confirming the fixes.

## 2025-11-26 00:23 – CapabilitySetupFeature language test fix

- Capability setup language tests now assert the state mirrors loaded languages and spy on the AppSettings client instead of nonexistent storage writes.
- Selecting a language in the test suite verifies we issue an AppSettings update, matching the reducer’s behavior and fixing the failing test.

## 2025-11-25 20:43 – Retire SetupSessionsClient

- Setup aggregator and Whisper setup flows now read session snapshots and run STT downloads directly via `CapabilitySessionsClient`, eliminating the proxy client.
- Removed `SetupSessionsClient` and its DI wiring from the app, wiring `SetupAggregatorClient` to `CapabilitySessionsClient` and folding the provisioning stream handling into the Whisper selection reducer.

## 2025-11-25 20:11 – Move setup UI onto SetupAggregator

- Setup tabs now subscribe to `SetupAggregator` snapshots for badge state and preferred-step selection, replacing the old setup validity wiring.
- Initial setup wizard and related flows read the same snapshots to gate navigation, making the standalone `SetupValidityFeature` redundant and removing it entirely.

## 2025-11-25 22:04 – SetupAggregator validation parity

- Moved the STT/TTS resource + language validation into `SetupAggregator`, including installable checks and supported-language gating so every snapshot now mirrors the rules from `SetupValidity`.
- Wired the aggregator to observe `AppSettings.languageCode` and refresh STT/TTS channels whenever it changes, keeping chat audio and health overlays in sync with the user’s language.
- Threaded storage installables and the live `AppSettings` store into `SetupAggregatorClient.live`, then updated `ValdisApp` to pass those dependencies through the client.

## 2025-11-25 20:50 – STT/TTS language validation

- Removed `languageCode` from `STTParams`, keeping the type as an empty payload while passing AppSettings’ language directly when starting Whisper transcriptions so the capability no longer depends on persisted params.
- STT/TTS session state now exposes `supportedLanguages` (normalized to base language codes from the providers), letting SetupValidity flag `languageMismatch` using only canonical session data while still verifying the selected models/voices.

## 2025-11-25 20:29 – Capability inventory validation

- Setup validity now enforces that every connected capability selection references a resource present in the session inventory, surfacing `resourceMissing` as soon as models/voices disappear.
- LLM drops the server-backed shortcut and TTS reuses the inventory voice snapshot for language checks, keeping all capability gating aligned on the same inventory source.

## 2025-11-25 18:53 – Language selection cleanup

- Removed the background language controller; `AppSettingsFeature` now seeds the default language once (writing it to defaults when missing).
- Capability setup simply mirrors `AppSettings.languageCode`, while the Apple TTS setup remains the only place that applies a default voice when the user opens it.
- Setup validity now listens to language changes and marks STT/TTS invalid with a language mismatch reason until the user reapplies those selections.

## 2025-11-25 18:11 – TTS voice follows language

- Added a TTS language controller that observes AppSettings, fetches the provider voice list, and applies the first option via storage so chat playback switches voices automatically.
- Setup’s voice picker now renders capability-provided ordering directly instead of re-sorting locally.

## 2025-11-25 17:02 – Audio chat auto TTS

- `ChatInterfaceView` now reports the current interaction mode to `ChatRootFeature`, and audio mode automatically triggers TTS playback of the latest assistant message once a response completes.

## 2025-11-25 16:36 – TTS stream forwarding in-session

- Consumed TTS playback events inside `withTtsSession` to avoid captured stream mutation warnings while forwarding playback lifecycle to the client.

## 2025-11-25 16:16 — TTS playback stream events

- Enforced a single active Apple TTS playback and emit lifecycle events from the capability.
- Text-to-speech client now drives state from the capability playback stream instead of local flags.

## 2025-11-25 16:23 – AppleSynthPlayback isolation fix
- Removed `@MainActor` isolation from `AppleSynthPlayback` to satisfy `AVSpeechSynthesizerDelegate` conformance without cross-actor warnings while keeping playback control on the main thread.

## 2025-11-25 16:26 – AppleSynthPlayback Sendable guard
- Declared `AppleSynthPlayback` as `@MainActor` with `@preconcurrency AVSpeechSynthesizerDelegate` and `@unchecked Sendable` to avoid Sendable diagnostics while still confining work to the main thread.

## 2025-11-25 15:27 – TTS single-stream spec added
- Updated the TTS task doc to require a single active playback stream (stop previous on new start, `activeId` only for initiator UI/logs) and to add session events for synthesis start/finish/fail.

## 2025-11-25 15:19 – Unified chat toolbar buttons
- Extracted a reusable chat message toolbar button to share styling between copy and TTS play/stop controls.

## 2025-11-25 15:08 – TextToSpeechClient wired live
- Injected the live `TextToSpeechClient` into app dependencies (`ValdisApp.swift`) so TTS prepare/speak/stop use the real capability-backed client instead of unimplemented stubs.

## 2025-11-25 14:00 – Per-message TTS controls
- Added per-assistant-message play/stop control next to copy in the chat view, wiring it to `ChatSpeechFeature` for manual TTS playback.

## 2025-11-25 13:40 – TTS playback cancellation handled
- Treated TTS playback cancellation as benign in `ChatSpeechFeature` to avoid surfacing errors when stopping or leaving the chat.

## 2025-11-25 13:32 – TTS UI toggle removed
- Clarified the TTS task: no separate auto-play toggle in `ChatInterfaceView`; audio mode always auto-plays, text mode relies on per-message manual play.

## 2025-11-25 13:28 – ChatSpeechFeature skeleton
- Added `ChatSpeechFeature` reducer with session observation, TTS prepare/speak/stop handling, and error propagation via `CapabilityError`.
- Wired the speech feature into `ChatRootFeature` lifecycle (`onAppear`/`onDisappear`) so TTS state tracks the `.tts` session.

## 2025-11-25 13:15 – TextToSpeechClient access cleanup
- Made helper methods in `TextToSpeechRuntime` private to avoid private-type return leaks after scoping `PreparedSelection` privately.

## 2025-11-25 13:11 – TextToSpeechClient isolation fix
- Marked `validate` as `nonisolated` in `TextToSpeechRuntime` so session/provider checks compile when used inside the TTS session closure.

## 2025-11-25 13:09 – TextToSpeechClient actor hop fix
- Ensured `startSynthesis` runs on the `TextToSpeechRuntime` actor (weak self hop) to satisfy actor isolation and avoid compile errors.

## 2025-11-25 13:07 – TextToSpeechClient error cleanup
- Finished migrating `TextToSpeechClient` validation to `CapabilityError` by removing leftover references to the old client error type in session/provider guards.

## 2025-11-25 13:01 – TextToSpeechClient uses CapabilityError
- Swapped custom TextToSpeechClient errors for the shared `CapabilityError`, keeping provider/voice/session validation while avoiding a parallel error type.

## 2025-11-25 12:58 – TextToSpeechClient dependency
- Added `TextToSpeechClient` dependency wired through the `.tts` capability/session with prepare/speak/stop/reset APIs and runtime safety (provider/voice checks, cancellation, reset).

## 2025-11-25 12:35 – Chat TTS client calls capability
- Updated the TTS task to route `TextToSpeechClient` through the `.tts` capability/session and leave AVFoundation usage inside the provider only.

## 2025-11-25 12:33 – Chat TTS stop semantics clarified
- Clarified that when `RecordingKey` changes we stop TTS and do not resume on the current message; playback resumes only on the next assistant reply or manual play on a message.

## 2025-11-25 12:31 – Chat TTS stops on recording key change
- Added a guard in the TTS task: when `RecordingKey` changes (channel/conversation/language), stop any ongoing playback so audio doesn’t leak across contexts.

## 2025-11-25 12:28 – Chat TTS assistant-only playback
- Updated the TTS task to skip user transcript playback entirely and keep controls/responses scoped to assistant messages.

## 2025-11-25 12:27 – Chat TTS audio-only scope
- Clarified the TTS task to auto-play only in the chat’s audio mode, keeping text mode silent by default.
- Added a per-message play/stop control (next to copy) so any message can be read on demand.

## 2025-11-25 05:04 – Shared language flows for STT/TTS
- Moved language to AppSettings and drive it from the LLM picker; Whisper/Apple TTS setup stores now listen to AppSettings instead of role selections.
- TTS setup now treats the voice ID as the selection resource and removes its language picker while still filtering by the shared language.
- STT uses the shared language only (picker removed), and chat recording keys include language so active transcriptions restart when it changes.

## 2025-11-25 03:53 – TTS selection feature split
- Broke `TTSSelectionFeature` into a folder with reducer, effects, responses, and definitions separated for readability, loosening access control to allow cross-file helpers.
- Kept existing behavior intact while isolating voice refresh/apply helpers and response payloads into their own files.

## 2025-11-25 02:35 – Chat conversation feature split
- Split `ChatConversationFeature` into a folder with the core type/dependency definitions and pushed the reducer + helpers into dedicated files to shrink the monolith.
- Kept the existing surface intact while relaxing access where needed so helpers can live outside the former single file.

## 2025-11-25 01:17 – Global language selection (LLM setup)
- `CapabilitySetupView` now shows a language picker for the LLM setup, loading supported codes via `AppleTTSVoiceCatalog.shared.load` and keeping the choice independent of capability sessions.
- `CapabilitySetupFeature` threads `RoleSelection.languageCode` through provider selection writes and persists user changes directly via storage, resolving a default when none was set.
- Added coverage for language persistence in `CapabilitySetupFeatureTests` to verify both auto-defaulting and manual selection writes.

## 2025-11-23 19:38 – Keep Ollama context tweaks on poke
- `OllamaSetupFeature` now pokes the stored selection without rewriting its resource/params payload, so the Ollama context slider no longer resets after “Poke”.
- Added an `OllamaSetupFeatureTests` scenario that covers the missing-selection bootstrap and verifies we persist without writing dummy params.
- Kept emitting the selection write (without changing resource/params) so the capability registry still receives the “poke” touch and reconnects immediately.
- When the provider snapshot already matches storage we directly invoke `CapabilitySessionsClient.refreshInventory(.llm)`, forcing a fresh `listModels` without mutating storage.

## 2025-11-23 17:47 – Ollama context length control
- Stopped clearing selection params across setup flows so LLM/STT/TTS remember their language/voice/context tweaks instead of silently resetting them.
- Extended `LLMParams` with an optional `maxPromptTokens` knob that the Ollama capability now uses for trimming/`num_keep`, and exposed an Ollama-only slider (4k–256k, 4k steps) in the LLM setup UI.
- Kept existing `maxContextMessages` history trimming while letting the new slider persist independently, so history limits and token window tuning no longer fight each other.
- `InferenceRunner` now logs the concrete context settings alongside the “Starting inference” metadata so debugging param mismatches is straightforward.

## 2025-11-23 06:30 – Whisper live error type stub
- Added the `LiveAudioStreamTranscriberError` code/message catalog that covers every `TranscriptionEvent.error` string so we can later replace raw literals with structured cases inside the live transcriber.
- Renamed `SttCapabilityError` to the reusable `CapabilityError` and kept the same custom-message/default-code pattern so capability errors can override user-facing text while still tracking structured codes (defaults to `.unknown` when omitted).
- Removed the bespoke `WhisperTranscriberError` in favor of throwing/handling `CapabilityError` directly inside the Whisper STT capability and tests.
- Expanded `CapabilityError` (new codes + ProviderError bridge) and refactored all STT flows (factory, sessions client, registry, capability start/end) to surface `CapabilityError` instead of `ProviderError`.
- Wired `LiveAudioStreamTranscriberError` through the runtime so `TranscriptionEvent.error` now carries a full `CapabilityError`, letting ChatAudioFeature and tests react to structured error codes instead of raw strings.

## 2025-11-23 06:17 – Skip history sync for local conversations
- `ChatConversationFeature` now only boots the history sync pipeline when the session reports a server-backed provider, so purely local chats (including STT-driven transcripts) no longer spam “History sync cancelled” logs right after sending a message.
- Provider-related checks now read directly from `sessionState.provider` (no more per-conversation `activeProvider` shadow), ensuring we always honor the latest capability selection.
- Session-connected transitions reuse the same guard, keeping local providers in the `.idle` history phase while still flushing buffered messages immediately.
- Refreshed `CapabilitySessionRegistryTests` to avoid `ContinuousClock` so they run reliably even inside host-application test harnesses.

## 2025-11-23 05:43 – Whisper started event fires immediately
- Dropped the one-second warmup in `LiveAudioStreamTranscriber`, so `.started` emits as soon as audio samples arrive and the start watchdog no longer trips after short utterances.
- Updated `docs/whisper-kit-library.md` to describe the immediate started event and keep the UI-only semantics documented.

## 2025-11-23 05:31 – Whisper start watchdog + error teardown
- `WhisperTranscriberRuntime` now keeps a single start watchdog that fails fast (error + teardown) when no audio arrives within ~7 s, so “Preparing speech…” no longer hangs on silent/invalid inputs.
- `LiveAudioStreamTranscriber` now stops the audio processor on every error and deduplicates error events, ensuring the mic indicator shuts off before propagating `.error/.finished`.
- Documented the watchdog/error behavior in `docs/whisper-kit-library.md`.

## 2025-11-23 05:18 – Whisper warmup stop fix
- `WhisperTranscriberRuntime.stopRecording` now tears down the live transcriber even if `.started` never fired, so <1s taps no longer leave the microphone stuck recording in the background.
- Updated `docs/whisper-kit-library.md` to spell out that `.started` is UI-only and that we always stop the audio engine on early cancels.

## 2025-11-23 05:15 – Whisper stop semantics documented
- Captured the intentional “stop equals cancel” behavior in `docs/whisper-kit-library.md`, clarifying that manual mic stops drop pending buffers even though we always tear down the WhisperKit actor.
- Annotated `LiveAudioStreamTranscriber` and `WhisperTranscriberRuntime.stopRecording` with spec references so future reviewers understand why we skip flushing pending speech on manual stops.

## 2025-11-23 04:55 – Local flush unblocks overlapping sends
- Local-mode flush now drops the `isFlushInFlight` gate as soon as ingestion finishes and keeps its effect cancellable-free, so new user messages immediately cancel the previous inference instead of waiting for completion.
- Added reducer coverage that stages two local sends back-to-back and asserts both flushes run while the original inference task is still suspended.

## 2025-11-23 01:42 – Drop unconfirmed transcript segments
- Removed `unconfirmed` payloads from `TranscriptionEvent.Snapshot` and stopped emitting them from the live Whisper runtime so we only track confirmed text.
- Forced `LiveAudioStreamTranscriber` to confirm every emitted segment (`requiredSegmentsForConfirmation = 0`) so whispers during long pauses no longer get stuck in limbo.
- Whisper runtime now diffs each state change and only emits newly confirmed segments, so reducers don’t need to slice arrays to find fresh text.
- A new `.started` transcription event fires on the first Whisper state change so the voice UI can drop its preparing spinner before the first transcript chunk arrives.
- Live audio transcriber now emits simple events: after ~1.5 s of silence it transcribes the pending audio chunk, sends it as a single transcript event, and drops local buffering/state diffs entirely.
- ChatAudioFeature now streams every confirmed chunk straight into `sendMessage` (no local transcript buffer or auto-commit timer) and exposes a lightweight `previewText` for the mic UI.
- Renamed the snapshot payload to `transcripts` (plus `text`) so downstream code no longer relies on Whisper’s “confirmed” wording.
- Updated chat audio state/tests to operate on confirmed segments exclusively (preview now reflects only the committed tail, and snapshot logs no longer reference unconfirmed counts).

## 2025-11-23 01:29 – Live transcriber rename
- Renamed the WhisperKit reference actor/file to `LiveAudioStreamTranscriber` across the project as a first step toward the new streaming plan.

## 2025-11-23 00:48 – Whisper transcriber file rename
- Renamed the local WhisperKit reference file to `WhisperAudioStreamTranscriber.swift` so it matches the contained type and upcoming edits.

## 2025-11-23 00:40 – Chat audio permission banner removed
- Dropped the in-app microphone-permission banner/actions (`isPermissionPromptPresented`, open-settings button); we now rely entirely on the system prompt and surface failures only through the generic error overlay.

## 2025-11-23 00:34 – Chat audio auto-start removed
- Removed the auto-start state machine/fallback UI from `ChatAudioFeature`, so voice capture now begins only when the user hits the mic button (closing a source of unsolicited session churn).
- Simplified `ChatInterfaceView`/`ChatAvatarSurfaceView` accordingly (no more auto-start banners or spinner suppression); the reducer just tracks manual recording plus teardown on disappear.

## 2025-11-23 00:14 – Chat audio restart sequencing
- ChatAudioFeature now ends the previous STT transcription before starting a new one when the recording key changes, preventing Whisper from throwing “Another transcription is already running.”
- Restart flows reuse the new `startRecording` sequencing instead of issuing parallel stop/start effects, so rapid chat switches no longer trip the capability guard.

## 2025-11-22 20:30 – Chat audio stop flush
- Stopping voice input now flushes pending confirmed transcript text before clearing state, ensuring short recordings send even if `.finished` arrives late or not at all.

## 2025-11-22 20:07 – Chat audio finish flush
- STT finish now flushes pending confirmed transcript text before clearing state so quick mic stops still send the last utterance; the auto-commit timer is cancelled only after the flush.

## 2025-11-22 18:44 – Chat audio preparing overlay fix
- Clear the preparing flag once the first Whisper snapshot arrives (and end auto-start) so the voice UI leaves the spinner as soon as text starts streaming.

## 2025-11-22 18:32 – Chat audio transcript fixes
- Auto-commit timer now consumes newly confirmed segments instead of marking them committed on snapshot, so spoken text sends again.
- Live transcript preview uses unconfirmed segments once more, restoring in-progress Whisper text in the UI.

## 2025-11-22 18:19 – Setup snapshot exposes resource id
- Setup health snapshot now carries the selected resource ID on each capability channel so downstream clients can read the current model/voice selection.

## 2025-11-22 17:53 – Whisper start failure reset
- Reset the Whisper transcriber runtime and clear pending transcription tasks on any start failure so retries after a missing mic/device error don’t crash `performStartTranscribe`.

## 2025-11-22 15:29 – Chat auto-commit simplification
- Dropped the `autoCommitPending` flag and now restart the auto-commit timer any time confirmed Whisper text changes (cancellable timer prevents duplicates and captures updates within the same segment).

## 2025-11-22 14:28 – Whisper audio processor hook
- Added a local `WhisperAudioProcessor` subclass wired into WhisperKit config to allow future microphone tweaks without forking the dependency.

## 2025-11-22 12:19 – Chat audio error overlay
- Chat audio view now shows active STT errors centered over the mic UI so microphone/permission failures are visible without leaving the screen.
- Audio interaction copy is English-only (error/preparing prompts and fallback CTAs).
- Chat audio no longer auto-sends on Whisper `.final`; we rely on timer-based commits during the live stream and use final only when the stream ends.
- Auto-commit now uses only confirmed Whisper segments; pending hypotheses stay out of both the sent text and the on-screen transcript.
- Whisper transcriber now emits an explicit error if the audio stream never starts (e.g., CoreAudio refuses to spin up) instead of finishing silently.
- Fixed Whisper transcriber context mutation so transcriber/task references are stored correctly instead of being dropped through optional chaining.
- Added a reference copy of WhisperKit’s `AudioStreamTranscriber` (guarded out of build) at `Valdis/Core/WhisperKit/AudioStreamTranscriberReference.swift` for inspection.
- Marked the reference transcriber state/callbacks as `Sendable` so it compiles cleanly under Swift 6 concurrency checks.

## 2025-11-22 01:22 – Whisper early error events
- Whisper transcriber now installs the recording context before kicking off the stream task so failures (e.g., missing input) still emit events instead of being dropped on startup.

## 2025-11-21 23:29 – Ollama model refresh updates inventory
- LLM setup view now listens for inventory changes (not just phase/provider), so refreshing after `ollama pull` updates the model list immediately.

## 2025-11-21 23:15 – Whisper segment logging + decoder cleanup
- Whisper transcriber now logs each confirmed segment line-by-line as `"Whisper segment: …"` without stream identifiers to aid debugging delayed deliveries.
- Removed the manual special-token stripping; decoding now relies on `skipSpecialTokens` in `DecodingOptions` for cleaner, faster segment emission.

## 2025-11-21 22:52 – Whisper mic missing input guard
- Whisper transcriber now preflights audio inputs and surfaces a clear error when no input device is available instead of crashing the AVAudio engine tap.
- Whisper STT maps the microphone-unavailable error to a user-facing message so the capability fails gracefully.

## 2025-11-21 18:16 – Whisper intent doc checklist
- Added checkboxes to `docs/tasks/whisper-intent.md` and noted that each stage should be ticked before committing once completed.

## 2025-11-21 18:07 – Whisper intent-based transcriber doc
- Added `docs/tasks/whisper-intent.md` outlining the Russian plan to keep `AudioStreamTranscriber` alive for the whole intent, slice auto-commits by confirmed segment offset, and avoid per-commit restarts (critical for iPhone background where `stopTranscribe` can turn the mic off). The doc now starts with a test-triage-first step so we drop outdated cases before fixing logic.

## 2025-11-21 18:00 – Whisper audio chain doc
- Added `docs/architecture/whisper.md` to map the call graph between `ChatAudioFeature`, `SttSession`, and `WhisperSttCapability`, clarifying that the UI drives STT via capability sessions while WhisperKit stays encapsulated inside the capability.

## 2025-11-21 14:55 – STT transcription restarts on context changes
- Added a recording context key (mic tap + STT channels + conversation) and restart logic in `ChatAudioFeature` so mic streams cancel and relaunch whenever the key changes, keeping transcribes aligned with the latest selection.
- Grouped recording state into a `RecordingContext` and drive auto stop/restart solely from the recomputed key (readiness now folds into the key instead of extra guards); UI state now derives from the active recording intent instead of a separate mode.
- Simplified recording UI flow by removing the review mode and flattening auto-commit flags (no `AutoCommitState` wrapper).

## 2025-11-21 13:27 – ChatAudio selection guard removed
- Simplified `ChatAudioFeature` by dropping the model-selection guard/fallback path and the previous-model tracking/logging, relying on session updates to handle selection changes.
- Wired the STT capability factory to expect `StorageInstallablesClient` while keeping dependency defaults compiling.

## 2025-11-21 02:16 – Whisper transcriber reuse plan
- Drafted `docs/tasks/new-whisper.md` outlining reuse of a single `AudioStreamTranscriber` while the mic UI is active, to reduce churn and crashes before changing tests.

## 2025-11-21 02:25 – Whisper VAD always on
- Whisper transcriber now always relies on the built-in voice-activity detector; the configuration flag was removed so VAD stays enabled without extra wiring.

## 2025-11-21 02:30 – Whisper transcriber reuse mechanics
- Whisper runtime now reuses a single `AudioStreamTranscriber` per mic session instead of recreating it; timeout restarts still stop/start the stream, but the transcriber instance is kept alive.

## 2025-11-21 03:52 – Whisper decoding opts tightened
- Disable prefill prompts and enable auto language detection only when no language is provided to reduce upfront latency on live streams.

## 2025-11-21 02:20 – Whisper restart helper
- Added `restartRecording` to `WhisperTranscriberClient` to combine stop+start for timeout-driven restarts while keeping tests unchanged.

## 2025-11-21 01:55 – Whisper prepare reuse
- `WhisperTranscriberRuntime` reuses the prepared WhisperKit runtime when the requested model/language config is unchanged, reducing repeated setup while keeping stop/start semantics the same.

## 2025-11-21 01:52 – Whisper final logging
- Whisper transcriber now logs the raw WhisperKit final state before emitting the `.final` event, so we can inspect the unfiltered payload.

## 2025-11-21 01:28 – Whisper permission ordering + docs
- Request microphone permission before Whisper model preparation to avoid loading/downloading when access is denied.
- Documented WhisperKit library behavior (prep, permission, streaming, stop/reset, completion flow) in `docs/whisper-kit-library.md`.

## 2025-11-21 01:25 – Whisper stop ordering fix
- Adjusted Whisper stop ordering to stop the transcriber before canceling its task to avoid AVAudio engine teardown crashes during shutdown.

## 2025-11-21 01:20 – App settings opener shared
- Moved `AppSettingsOpener` into a global dependency file, wired it through `ValdisApp`, and pointed it at the shared `SystemSettingsOpener` utility for opening microphone privacy settings without UI imports in reducers.

## 2025-11-21 00:55 – Whisper stop keeps final snapshot
- Restored Whisper transcriber stop flow to keep contexts alive during shutdown so final partial/final events still deliver before finishing.
- Extracted a main-actor `SystemSettingsOpener` utility for opening microphone privacy settings without pulling UI deps into reducers.

## 2025-11-21 00:48 – Whisper restart crash guard
- Whisper transcriber shutdown no longer crashes when a stream fails to start or tears down without producing audio; we skip tap removal for non-started streams and finish cleanly before the next prepare.

## 2025-11-21 00:19 – Whisper endTranscribe idempotent
- Whisper STT `endTranscribe` now returns cleanly when the transcription already finished, avoiding spurious `operationFailed` errors after `.final/.finished` events.

## 2025-11-21 00:19 – ChatAudio stop logging
- Chat audio reducer now logs transcription stops, finishes, cancels, and error payloads so we can see why the mic shuts off.

## 2025-11-20 23:46 – History resume expectation
- `ChatConversationFeatureTests.testHistorySyncStartsResponseWhenLastMessageIsUser` now validates the history-resume path via `resumeResponse` requests (not submit), checking provider/model wiring and ensuring the replayed request targets the synced conversation.

## 2025-11-20 23:39 – Realtime inference prompt expectation
- `RealtimeRoutesIntegrationTests.testRealtimeInferenceCompletesThroughLocalPipeline` now asserts the prompt and echo text without redundant `User:` prefix, matching the local message facet’s current prompt normalization.

## 2025-11-20 23:07 – ChatAudioFeature test fixes
- ChatAudioFeature now sources transcription IDs from the `IdGenerator` dependency, and `ChatAudioFeatureTests` use deterministic UUID streams plus sendable STT harnesses/locked session state to satisfy Swift 6 concurrency checks and keep expectations aligned with restart flows.

## 2025-11-20 19:27 – Whisper transcriber surface trimmed
- Removed app-wide dependency wiring for `WhisperTranscriberClient`; the Whisper STT capability now owns the runtime directly, keeping the transcriber surface scoped to the capability and shedding unused DI plumbing.

## 2025-11-20 19:06 – ChatAudioFeature tests through STT sessions
- `ChatAudioFeatureTests` now drive recording flows via `CapabilitySessionsClient.withSttSession` + the `SttSession` harness, consuming `SttSessionEvent.transcription` payloads instead of the legacy `WhisperTranscriber` stream and asserting restart/teardown through `startTranscribe`/`endTranscribe` call tracking.

## 2025-11-20 15:30 – 4.1 Завершить перепрошивку редьюсера
- `ChatAudioFeature` now treats `.transcription(.finished/.error)` as the single teardown point: every stop/cancel/autocommit/restart flow clears `activeTranscriptionID`, resets auto-commit, cancels timers, and only restarts once the capability acknowledges the prior stream, so the reducer no longer gets stuck in a phantom “recording” state.

## 2025-11-20 13:20 – SttSession transcription lifecycle
- `SttSession` now tracks active `transcriptionID`s, adds them when `startTranscribe` is called, removes them on `.transcription(.finished/.error)`, and invokes `capability.endTranscribe` if the session tears down while a stream is still running so Whisper runtimes stop cleanly.
- Abrupt teardown keeps forwarding `SttSessionEvent.transcription` through the same buffered `AsyncStream`, and new tests assert teardown cancels unfinished streams while ignoring already finished ones.

## 2025-11-20 12:46 – Whisper capability streaming runtime
- `WhisperSttCapability` now embeds the Whisper transcriber runtime: `startTranscribe` resolves `STTParams` (model fallback + language), prepares WhisperKit, streams `TranscriptionEvent` values as `SttSessionEvent.transcription`, and enforces a single active transcription per session while `endTranscribe` stops the live stream.
- Transcriber failures (permission denied, tokenizer missing, unsupported sample rate, etc.) emit `SttSessionEvent.error` with provider/transcription metadata, and deterministic tests cover happy-path streaming, stop, and error propagation.

## 2025-11-20 10:17 – Whisper capability streaming plan
- Captured the migration scope in `docs/tasks/whisper-cap.md`, outlining how to extend `SttSessionEvent`, add real `startTranscribe`/`endTranscribe` handling to `WhisperSttCapability`, and rewire `ChatAudioFeature` through `CapabilitySessionsClient` instead of the local transcriber runtime.
- Documented exclusions, verification steps, and cleanup items so the next increment can proceed without broad refactors outside the STT stack.

## 2025-11-19 22:49 – Whisper stream teardown guards
- WhisperTranscriberRuntime now tracks each recording session as a dedicated context (transcriber + continuation + task), stops only that context on teardown, and leaves its continuation alive until `.final/.finished` are delivered — auto-commit receives the last snapshot, and the next auto-started stream isn’t interrupted by a delayed stop.

## 2025-11-19 19:42 – Whisper auto segmentation
- Silence timer + spontaneous Whisper `.final` events now both funnel through the same auto-send path: the reducer immediately commits the transcript, keeps the mic UI “on”, and restarts WhisperKit without re-preparing so users can keep speaking without taps.
- Added `ChatAudioFeatureTests.testFinalSnapshotCommitsAndRestartsWithoutTimer` for the natural-final path and documented the completed lifecycle bullets in `docs/tasks/whisper-kit.md`.

## 2025-11-19 17:20 – Chat audio auto-start
- ChatAudioFeature now tracks the active conversation + interaction mode, auto-starting Whisper when `.audio` is shown with a connected STT session and suppressing the preparation overlay via the new `isAutoStarting` flag.
- MainView publishes conversation/interaction changes into the audio reducer so returning to chat immediately resumes the mic without extra taps, and ChatAvatarSurfaceView consumes the new flag to avoid flicker.
- Added `ChatAudioFeatureTests.testAutoStartTriggeredWhenAudioModeReady` to lock in the autostart path alongside the existing regression suite.
- Auto-start now fails closed: permission denials or two back-to-back preparation errors trigger a fallback banner that switches chat back to text, tells the user why the mic is off, and surfaces a CTA (open Settings or retry audio) so the recovery path stays obvious.

## 2025-11-18 22:50 – WhisperKit silence auto-commit
- ChatAudioFeature now keeps the mic UI live by stopping WhisperKit on the silence timer, auto-committing the flushed `.final` transcript, and immediately spinning a fresh stream (without re-preparing), with new state flags/tests covering the restart + timer wiring.
- Recording now tears down the Whisper stream whenever SetupAggregator reports an STT issue or the session disconnects, and it auto-restarts with the latest capability selection when users change models mid-stream (tested via the new disconnect regression).
- Special-token filtering is re-enabled so streaming/buffered snapshots drop tokenizer IDs ≥ `specialTokenBegin` while still stripping WhisperKit's "Waiting for speech..." placeholder before surfacing text.

## 2025-11-18 17:05 – Chat audio transcription reducer
- Added `ChatAudioFeature` to `ChatRootFeature`, wiring it to `SetupAggregator` + `.observe(.stt)` so the audio interaction mode can gate recording on configured Whisper sessions, stream transcription events, and forward final transcripts straight into `ChatConversationFeature`.
- Scoped `ChatInterfaceView` to the new reducer, updated the placeholder controls to drive `.recordButtonTapped`/`.stopTapped`/`.cancelTapped`, and introduced `ChatAudioFeatureTests` to cover the happy path, guard rails, and cancel/reset flows.

## 2025-11-18 21:18 – WhisperKit streaming plan
- Documented the follow-up plan in `docs/tasks/whisper-kit.md` for silence-based auto-commit (stop + immediate restart of the WhisperKit stream so the mic stays live) and for filtering Whisper special tokens by dropping any tokenizer IDs ≥ `specialTokenBegin` (parity with the CLI’s `skipSpecialTokens` flag). No code changes yet.

## 2025-11-18 13:13 – Whisper runtime client
- Added the `TranscriptionEvent` domain type and a live `WhisperTranscriberClient` that spins up a WhisperKit streaming actor, manages microphone permission/AVAudioEngine, exposes prepare/start/stop/transcribe/reset operations, and ships deterministic test helpers.
- Hooked the new client into the dependency graph (with DI wiring in `ValdisApp`) so features can request live or test transcribers directly.

## 2025-11-18 11:12 – SetupAggregator base layer
- Renamed the health aggregator type/client/dependency surface to `SetupAggregator`, updated `ValdisApp`, `SetupHealthCheckFeature`, and the setup test harness to the new dependency key, and ensured the DI helpers expose the actor under the neutral name.
- Refreshed the WhisperKit task notes and historical changelog entries so documentation consistently references `SetupAggregator`.

## 2025-11-18 10:44 – Apple TTS picker prioritizes voice quality
- Apple TTS voice picker now reorders Premium/Enhanced voices to the top (while keeping the built-in names) so users can quickly pick the higher-fidelity options.

## 2025-11-15 16:49 – Local retry button surfaces once
- Chat conversation banners now only reflect reducer-driven errors so conversation-state failures render once inside the placeholder row instead of twice.
- Local providers expose the Retry affordance and `retryActiveInference` replays the latest prompt through `LocalMessageFacet`; added a dedicated unit test to cover the path.

## 2025-11-15 14:02 – Unfinished LocalMessageFacet streaming
- `ConversationRepo.resetStreamingStates()` now marks any lingering `.streaming` conversations as `.error("Unfinished response")`, so unfinished local responses surface as errors after a restart.
- The cleanup runs once during app startup (and no longer inside `RealtimeRoutes`), matching the simplified task scope.
- Server-backed autoresume now sends a bare `conversation.response.create`: `reply_to` became optional everywhere, `ChatClient`/`ServerBackedMessageFacet` gained a dedicated resume API, and `ChatConversationFeature.resumeResponseAfterHistoryIfNeeded` no longer replays the buffered user text.

## 2025-11-15 13:09 – Structured Ollama prompt builder
- `LocalMessageFacet`/`InferenceRequest` now send raw `MessageSnapshot` history (no `LocalPromptBuilder`/segment logs), keeping only the trimmed user utterance as the prompt text for bookkeeping.
- Introduced `OllamaPromptBuilder` + protocol helper to map snapshots (with `LLMParams` limits) into Ollama chat messages; updated unit tests accordingly.
- `OllamaLlmCapability` now builds `/api/chat` bodies from those messages, logs the exact JSON payload before sending, and rejects empty histories instead of falling back to concatenated prompts.

## 2025-11-15 12:21 – LLM prompt segments logging (reverted)
- Superseded by the 13:09 structured builder work; local facet logging was removed in favor of capability-level JSON logging.

## 2025-11-15 03:45 – Server-backed handshake waits for reconnect
- LLM handshake failures for server-backed providers now just mark a pending rehandshake and wait for the transport’s reconnect instead of looping `listModels` retries, keeping inventory probes from flooding while a socket is offline; added a regression test to lock this in.

## 2025-11-15 03:30 – Server-backed listModels counter
- Added a temporary `ServerBackedLlmListModelsCounter.shared` helper that increments whenever `ServerBackedLlmCapability` handles `listModels`, logging the running total for quick instrumentation.

## 2025-11-15 02:59 – conversation.response.create retired client-side
- Local chat and server-backed facets now send `conversation.items.create` with the `create_response` envelope embedded, so we no longer emit standalone `conversation.response.create` events from the client.
- `ChatClient.submit` accepts a single items payload, validates the embedded envelope, and all corresponding tests/recorders were updated to reflect the streamlined contract.

## 2025-11-15 00:41 – Handshake inventory stays scoped
- LLM/STT/TTS handshake helpers now update `SessionState.inventory` only after confirming the emitting session matches the current connection entry, preventing stale providers from overwriting the active provider’s models/voices during selection changes.

## 2025-11-15 01:58 – LLM selection hydrates params
- Capability setup now decodes remembered `LLMParams` when reselecting a provider, so the stored temperature/context settings are applied alongside the remembered model ID instead of inheriting whatever params happened to be active previously.

## 2025-11-15 00:56 – STT/TTS connection failures stay scoped
- `finishSttConnectionFailure`/`finishTtsConnectionFailure` now ignore errors from stale connection attempts (using the per-entry UUID) instead of tearing down the live connection, so rapid provider switches or retries no longer leave those capabilities stuck in `.failed`.

## 2025-11-15 00:23 – LLM stale failures ignored
- `CapabilitySessionRegistry+LLM` now validates that connection/handshake failures belong to the current `llmConnection` entry (using per-entry UUIDs) before emitting synthetic failures or tearing down transports, so switching providers no longer drops the new session when a previous attempt completes with an error.
- Added `CapabilitySessionRegistryTests.testStaleHandshakeFailureDoesNotTearDownNewSession` to cover the scenario where provider A fails after provider B has already connected.

## 2025-11-14 23:48 – Server-backed LLM start retries
- `finishLlmConnectionFailure` now tears down the failed entry and schedules the handshake retry for server-backed providers too, ensuring remote transports retry after an initial boot failure instead of wedging until restart.
- Added `CapabilitySessionRegistryTests.testServerBackedStartFailureRetriesConnection` to lock in the regression.

## 2025-11-14 22:58 – Realtime errors stay scoped
- `RealtimeEventEmitter.sendError` now requires either a socket or conversation target and uses `ClientHub` subscriptions to deliver `ErrorEvent`s only to the initiating client while still broadcasting `conversation.updated` to everyone.
- Realtime routes, facets, and the inference runner plumb the conversation id through the new API, plus the tests were updated to exercise the scoped delivery path.

## 2025-11-14 19:35 – Setup aggregator stream
- Added the `SetupAggregator` actor/client pair that fuses session snapshots with capability selections, and wired `SetupHealthCheckFeature` to the new snapshot stream so the overlay updates off a single source of truth.
- Updated the setup tests to drive the reducer via snapshot actions and ensured `ValdisApp` boots the aggregator alongside the other global clients.

## 2025-11-14 13:58 – Sidebar keeps chat full height
- Wrapped the root layout in `MainView` with `ZStack` so the keyboard overlay no longer constrains the chat column’s height on iPhone when the sidebar is expanded.
- No other chat rendering changes were necessary; the composer now stays anchored just by fixing the stacking context.

## 2025-11-13 23:45 – Capability sessions drop connectionId
- `CapabilitySessionRegistry`/`CapabilitySessionStateRegistry` no longer track per-connection UUIDs. Each capability now owns a single `ConnectionEntry`, re-handshake intent is stored as a simple `pendingRehandshake[capability]`, and session transitions rely purely on the documented FSM (`disconnecting → disconnected → destroy → connecting → connected`).
- Rewrote the LLM/STT/TTS connection helpers to operate without tokens, deferring server-backed re-handshakes to transport reconnects and scheduling retries only when a fresh session is required. Tests were updated to assert behaviour via inventory snapshots/handshake call counts instead of connection IDs.
- Added the lifecycle invariant to `AGENTS.md` so future changes won’t reintroduce connection identifiers into the capability layer.

## 2025-11-13 22:50 – Server-backed handshake relies on transport reconnects
- Removed the registry’s internal handshake retry loop for server-backed LLM providers, so reconnect storms no longer spawn extra `listModels` requests. We now rely entirely on the websocket transport to emit a new `.connected` event before re-running the handshake.
- Added `CapabilitySessionRegistryTests.testServerBackedHandshakeDefersRetryWhileTransportDisconnected` to lock in the new policy.

## 2025-11-13 12:19 – Retire disconnect hooks
- Removed the realtime `BeforeDisconnectRegistry`, the `add/removeBeforeDisconnectHook` API surface, and the per-connection cancel helpers on chat/local/server facets. Websocket drops now just surface an error while history/local/server-backed cleanups run off `SessionState` transitions (`.disconnecting`), so `ChatClient`, realtime routes, and setup/session docs all describe the simplified lifecycle. Tests covering the hook plumbing were deleted and the remaining fixtures were updated to the leaner client contracts.

## 2025-11-13 21:52 – Session/state sync keeps history honest
- `withLlm/Stt/TtsSession` now capture the connection key before yielding and reject stale entries, so clients never see a mismatched session handle + `SessionState`. History resets are again triggered for provider changes and explicit capability resets (even without disconnect hooks), and the docs were updated to describe the tighter cancellation/reset flows.

## 2025-11-13 10:55 – Remove disconnect hooks
- Deleted the `add/removeBeforeDisconnectHook` plumbing (registry actors, setup clients, realtime routes, history/server facets) and now trigger history resets, local/server facet cleanup, and chat cancellations directly off `SessionState` transitions (e.g. `.disconnecting`). History pipeline watches provider/phase changes to request syncs, ServerBackedMessageFacet drops connection-scoped tokens, and tests/docs were updated to reflect the simplified lifecycle.

## 2025-11-13 09:41 – Features follow session phases
- Client-facing session state no longer exposes `connectionId`/`lastTransitionAt`: capability clients, leases, and disconnect hooks now share a single lifecycle key, and RealtimeObserverFeature, HistoryPipeline, LocalMessageFacet, ServerBackedMessageFacet, and setup flows all restart their work off explicit provider/phase transitions instead of ID diffs (history/session helpers now gate transports on the current provider, and setup `.task` observers key off `(providerId, phase)` tuples to stay in sync).

## 2025-11-13 01:25 – Connection ID removal plan
- Added `docs/tasks/connection-id.md` describing the staged approach for deleting `connectionId` from the capability stack so we can simplify the session model without another large-bang refactor.

## 2025-11-12 23:58 – Drop seq ack helpers
- Removed the unused `highestAcknowledgedSequence` plumbing from `MessageRepo`/`MessagesClient` and adjusted chat tests, so no API surface encourages rebuilding seq counters on the client.

## 2025-11-12 23:40 – Seq flags match the contract
- Dropped the client-side sequence shifting/normalization in `MessageStore`/`MessageRepo`; durable messages now keep the server-authored flag (`user = 0`, `assistant = 1`) and ordering relies on `(updatedAt, createdAt, seq, id)` rather than synthetic counters.
- `ConversationHistoryRequest`/`conversation.subscribe` now stream the full ordered transcript (no more `after_seq` math), and storage/tests (`MessageRepoTests`, `ServerBackedMessageFacetTests`, `ChatConversationFeatureTests`) cover the timeline-based ordering so late user promotions keep their assistant replies at the tail.

## 2025-11-12 22:05 – Server-backed reply stays last
- `MessageStore.promote` now shifts existing sequences forward when a remote promotion arrives out of order, so assistant replies promoted before their matching user temps still end up after the request once the server acknowledges the user message; added regression coverage in `ServerBackedMessageFacetTests.testLateUserPromotionKeepsAssistantAsLatest`.
- `ServerBackedMessageFacet` logs the resolved seq/cursor details whenever a temp promotion finishes, making it easier to trace whether temps disappeared or duplicative promotions ran.

## 2025-11-12 22:36 – Server-backed websocket broadcasts
- Wrapped server-backed LLM transports in `BroadcastingTransportConnection` and taught its realtime stream to replay the latest event (`.connected`, `.disconnected`, etc.), so capability sessions, history sync, and UI observers all see the same signal and reconnection handshakes can reach `.connected` again after a drop.
- Added `BroadcastingTransportConnectionTests` to prove the broadcaster fan-outs both realtime and provisioning streams, guarding against regressions where one consumer could starve the others.

## 2025-11-12 15:34 – Conversation error sits above the composer
- `ChatConversationView` now overlays its error banner at the bottom of the conversation container (with extra bottom padding), so failures appear right above the composer instead of pushing the transcript down from the top.
- Chat conversation errors reuse the same headline formatter as session failures (via `displayMessage`), so realtime/session banners only show the first sentence rather than dumping the full transport payload.
- Server-backed session failures now surface a concise hint ("Can't connect to the server-backed session. Make sure your Mac or VPN is online.") instead of the raw `NSURLErrorDomain` blob.
- `CapabilitySessionRegistry` keeps `SessionPhase` in `.connecting` until the provider handshake (`listModels`) finishes, so `.connected` now truly means the session is ready to serve requests.
- Server-backed LLM handshakes now automatically retry after failures, so reconnects recover without needing a manual “Poke”.

## 2025-11-12 14:49 – Registry owns selection streams
- Rewrote `CapabilitySessionRegistryTests`, realtime route helpers, and history session tests to drive the actor via `RoleSelectionRecord`/storage observers, dropping the `CapabilitySessionSelection` helper struct entirely.
- Removed the unused `CapabilitySessionsClient.updateSelection` surface plus the registry’s legacy `updateSelection(_:)` entry point; the actor now keeps per-capability provider snapshots internally and resolves every change directly from storage.
- Updated architecture docs (`docs/architecture.md`, `docs/architecture/setup.md`, `docs/architecture/setup-deep-dive.md`) and the selection refactor task to describe the per-capability flow and mark the migration complete.

## 2025-11-12 14:13 – Realtime response envelope
- `conversation.items.create` now accepts an optional `create_response` envelope carrying the response id, reply target, model and params; the server starts inference as soon as the items event lands and logs whenever a client omits the envelope.
- `ServerBackedLlmCapability` only emits one websocket command per submission, embedding the response metadata instead of issuing a separate `conversation.response.create`.
- Updated realtime route tests/integration coverage plus docs (`docs/architecture/inference.md`) to describe the new contract and keep regressions from reintroducing the two-event race.

## 2025-11-12 13:10 – Prompt history count logging
- `LocalMessageFacet` now logs how many messages are present in SwiftData right before building a prompt so we can see whether the history is unexpectedly empty when inference refuses to start.

## 2025-11-12 13:40 – Setup refresh stops hanging
- Both the LLM and TTS setup pickers now always clear their loading spinners after a refresh completes, even when the server returns the same inventory as before, so “Refresh list/voices” no longer hides the already-loaded rows forever.
- Matching tests (`LLMSelectionFeatureTests`, `TTSSelectionFeatureTests`) cover the new `.progress(isActive: false)` emission to ensure future changes don’t resurrect the infinite spinner.

## 2025-11-12 12:34 – Server cancels inference, not client
- Removed the unconditional `chatClient.cancelActive` call that fired on every `conversation.item_added` echo in `ChatConversationFeature`; the client no longer cancels a freshly submitted response as soon as the server mirrors the user message.
- This unblocks proper host-side cancellation logic (only when a new user message arrives during an active inference) and keeps the reducer from killing server-backed runs immediately.

## 2025-11-12 09:25 – Conversation state uses reducer flags
- Removed the `.sending` case from `ConversationState`/SwiftData, mapped legacy payloads to `.idle`, and updated storage/repos plus realtime DTOs for backwards compatibility.
- Chat flows now derive “sending” indicators from `historyPhase`, `isFlushInFlight`, and buffered messages; local facets stop mutating conversation state on ingest, and UI pulls a dedicated `isAwaitingResponse` flag.
- Updated docs/tests (incl. `ChatConversationFeatureTests`, `ServerBackedMessageFacetTests`, `LocalMessageFacetTests`) to reflect the server-authored state contract.

## 2025-11-12 08:57 – Server-backed conversations drive their own state
- `ServerBackedMessageFacet` no longer calls `conversations.updateState` or emits synthetic `conversation.stateChanged` events during stage/submit/cancel paths; it simply logs progress and waits for realtime `conversation.updated` payloads to hydrate SwiftData.
- Newly staged conversations start in `.idle`, and tests now cover that a `conversation.updated` event is what moves them into `.sending`/`.streaming` states.
- Updated `docs/architecture/inference.md` to note that server-backed runs treat the coordinator as the source of truth for conversation state.

## 2025-11-12 08:30 – History sync cancellation stays idle
- `HistoryClientActor.waitForHistoryTransport` now returns `.skipped` when the sync task is cancelled, so `syncConversation` simply exits instead of flagging the conversation as failed with “Connection unavailable”.
- Added `HistoryClientStateTests.testSyncCancellationWhileWaitingDoesNotFailConversation` to prove that cancelling a sync while waiting for the LLM transport leaves the conversation in `.waitingForSession` instead of `.failed`.
- Logged `history_sync_skipped_transport_cancelled` events whenever we bail out due to cancellation, making traces easier to follow.

## 2025-11-12 08:08 – Repeated poke logging & coverage
- `CapabilitySessionRegistryTests.testRepeatedSelectionRecordDoesNotRestartSession` proves that replaying the same `RoleSelectionRecord` (the “Poke” path) keeps the original websocket connection alive, so telemetry now matches the storage-only contract.
- `CapabilitySessionRegistry.applySelectionRecord` persists the incoming record (used by provider snapshot observers) and `applySelectionSnapshot` logs `provider_snapshot_unchanged`, giving us structured traces that show when a poke is ignored because nothing changed.
- The registry’s bootstrap task now uses an optional handle so tests can await storage observers without tripping actor initialization rules.

## 2025-11-12 06:45 – Poke relies on storage reconnects
- `OllamaSetupFeature` no longer calls `capabilitySessions.refreshInventory(.llm)` when the user taps “Poke”; the button now only writes to storage and lets the registry’s snapshot observers drive reconnects.
- Updated `OllamaSetupFeatureTests.testSubmitDoesNotTriggerInventoryRefresh` to assert no refresh call is issued, keeping coverage over the storage-only contract.
- `CapabilitySessionRegistry.refreshInventory` now looks at `SessionState.phase`: it re-runs the handshake only when `.connected`, restarts the session when `.idle` / `.failed` / `.noop`, and ignores requests while `.connecting` / `.disconnecting`, preventing redundant pokes.
- LLM/Whisper/TTS selection reducers now pass the current session phase into their refresh effects so the UI loaders stay active only when a handshake actually runs; new tests cover both the “connecting” no-op path and the “connected” path that waits for inventory to arrive.
- `CapabilitySessionRegistry` now streams both role selections and provider snapshots via `StorageSelectionClient.observe` / `StorageProviderInstancesClient.observe`, so the actor no longer depends on the SwiftData repositories directly.

## 2025-11-12 06:38 – Storage-driven reconnect contract
- `CapabilitySessionsClient` no longer exposes `updateSessionForCapability`; reconnects now flow entirely from selection/provider storage observers, and only the dedicated “Refresh” buttons call `refreshInventory`.
- Updated setup docs/tasks to describe the storage-only contract and adjusted the remaining tests/features to stop stubbing the removed API.

## 2025-11-12 06:24 – Storage snapshot reconnect coverage
- Added `CapabilitySessionRegistryTests.testStorageSnapshotEditsReconnectSession` to prove RoleSelection/ProviderInstance storage edits alone rebuild the active LLM session without manual pokes.
- Ran `swift test --filter CapabilitySessionRegistryTests/testStorageSnapshotEditsReconnectSession` to cover the regression.

## 2025-11-11 21:47 – History sync waits for transport
- HistoryClient now keeps retrying `capabilitySessions.historySessionSnapshot()` instead of timing out, so server-backed chats stay in the syncing phase until the shared LLM websocket is actually ready instead of surfacing “Connection unavailable”.
- Added `HistoryClientStateTests.testSyncWaitsForHistoryTransportBeforeDispatch` to lock the waiting behavior down by stubbing a delayed transport and asserting the sync completes successfully once it appears.
- `OllamaSetupFeature` no longer calls `CapabilitySessionsClient.updateSessionForCapability(.llm)`; storage writes alone trigger reconnects and we only refresh the model inventory, so “Poke” stops forcing redundant websocket restarts.

## 2025-11-11 21:09 – Registry API
- `CapabilitySessionRegistry`, `CapabilitySessionsClient`, and `InferenceSessionsClient` no longer accept `connectionId` arguments when borrowing LLM sessions/leases or history transports; the registry now resolves the correct connection via the task-local disconnect context.
- History and chat/inference clients (plus Hooks) now just call the simplified APIs, relying on returned state/tokens instead of threading IDs; tests/stubs were updated accordingly to reflect the single-session contract.
- Updated session architecture docs to describe the ID-free API and recorded the change in the changelog.

## 2025-11-11 18:41 – Server-backed message lifecycle logs
- `ServerBackedMessageFacet` now logs every staging/submission milestone (including connection tracking, streaming state transitions, inference completion/failure, and disconnect hooks) so we can trace server-backed traffic from the first keystroke through transport dispatch.
- Added shared metadata builders for conversation, connection, and boolean fields to keep the new log lines structured without duplicating UUID formatting logic inside the facet.
- `ChatConversationFeature` logs whenever a message is buffered, when stage completes, and why flush requests are accepted or deferred, so we can tell if the reducer is blocking submission before the facet even runs.
- History sync now waits for the shared LLM transport instead of immediately failing with “Connection unavailable,” keeping server-backed conversations in the pending state until the websocket is actually ready (and preserving the flush gating that depends on a successful sync).

## 2025-11-11 17:56 – Chat view always shows history
- Removed the `ChatConversationFeature.State.Mode` enum and its spinner overlays; the SwiftUI view now always renders whatever history is available and relies on `Conversation.state` for streaming/sending indicators.
- Local/session errors are tracked via `presentedError` and surfaced as banners alongside server-driven `.error` states, so we keep the messaging without hiding content.
- `ChatRootFeature` now forwards realtime envelopes straight into `ChatConversationFeature`, letting the new logging surface the full server-backed chain client-side.

## 2025-11-11 15:58 – Local inference keeps chat visible
- `ChatConversationFeature.flushBufferedIfNeeded` now only toggles `.loading` when no session is connected, so local (and connected) chats keep showing their history while inference runs.
- Added `ChatConversationFeatureTests.testLocalFlushKeepsModeIdleWhenConnected` to ensure the assistant view doesn’t hide messages during local submissions.

## 2025-11-11 15:17 – Server-backed inference emits replies
- `ServerBackedMessageFacet` now forwards successful inference completions through the realtime emitter so remote clients receive assistant messages instead of getting stuck streaming forever.
- Added `ServerBackedMessageFacetTests.testInferenceCompletionEmitsRealtimeMessage` using a recording emitter to prevent regressions.

## 2025-11-11 14:13 – Setup refresh error surfacing
- LLM, Whisper, and TTS selection reducers now react to `SessionState.phase == .failed`, piping the registry’s failure message through their existing `.response(.failed)` branches so manual refresh errors are visible again; added regression tests for each reducer.
- `OllamaSetupFeature` “Poke” now replays the capability session via `updateSessionForCapability(.llm)` and immediately drives a `refreshInventory(.llm)` handshake so users actually hit the new list-models flow even when the snapshot stays the same; covered by a new unit test.

## 2025-11-11 12:52 – Chat flush honors session state
- `ChatConversationFeature` now derives connectivity from `SessionState` via a new `hasConnectedSession` helper so server-backed flushes no longer defer when the registry already reports `.connected`.
- Added `ChatConversationFeatureTests.testFlushUsesSessionStateWhenLocalFlagStale` to lock the regression down.

## 2025-11-11 09:35 – Setup inventory refresh
- `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` now read their model/voice lists directly from `SessionState.inventory`, so initial loads wait on the registry handshake instead of issuing their own probes.
- Added `CapabilitySessionRegistry.refreshInventory` (exposed via `CapabilitySessionsClient`) so the setup “Refresh” buttons can re-run the active session’s handshake without rebuilding the connection; the updated reducer tests cover both the cached inventory path and the manual refresh flow.

## 2025-11-11 09:18 – STT/TTS handshake inventory
- `CapabilitySessionRegistry` now waits for STT model-support responses and TTS voice-list responses during handshakes, converting those payloads into `CapabilityInventoryItem.sttModel` / `.ttsVoice` snapshots that flow straight into `SessionState.inventory`.
- Added `CapabilitySessionRegistryTests.testSttHandshakePopulatesInventory` and `.testTtsHandshakePopulatesInventory` with lightweight inventory-reporting capabilities so regressions around these caches are caught immediately.

## 2025-11-11 09:10 – LLM handshake inventory
- `CapabilitySessionRegistry.performLlmHandshake` now captures `listModels` responses and stores them as `CapabilityInventoryItem.llmModel` entries inside `SessionState.inventory`, keeping the shared cache in sync with live sessions.
- Added `CapabilitySessionRegistryTests.testLlmHandshakePopulatesInventory` (plus a helper LLM capability) to ensure the handshake emits the expected inventory payload before the state transitions to `.connected`.

## 2025-11-11 09:05 – Transport events
- `CapabilitySessionRegistry.handleTransportEvent` now exits early for `.message` events so they no longer mutate `SessionState` while `.connected`, `.disconnected`, and `.failure` continue to update phase/failure as before.
- Added `CapabilitySessionRegistryTests.testTransportMessageDoesNotEmitSessionStateWhileConnectedClearsFailure` to guard against regressions where `.message` events emit state changes or `.connected` forgets to clear failures.

## 2025-11-11 07:05 – Setup tabs trust shared validity
- `SetupTabsFeature` now consumes the shared `SetupValidityFeature` store instead of the legacy `SelectionStatus` heuristic, wiring the store through `ValdisApp` and updating the tests plus provider-role checklist to reflect the new dependency.
- Documented the new launch-to-validity flow in `docs/architecture/setup-deep-dive.md`, covering how selections hit the registry, how `SessionStateFeature` feeds validity, and which updates re-trigger session refreshes.
- Tightened TTS setup: the reducer always reloads voices when a provider is selected, clears busy state as soon as voices arrive, and the Apple view refreshes automatically on shared store updates so “Refresh voices” is only needed as an explicit retry.
- `SetupSessionsClient` changelog/tests capture the 10 s periodic probe cadence and the new handshake retry logic; `CapabilitySessionRegistry` tests ensure local providers reconnect after handshake failures.
- Added a global “no implicit caches” rule to `AGENTS.md` so future reducers re-run flows unless explicitly told otherwise.

## 2025-11-11 05:48 – TTS voices auto-refresh on first open
- `TTSSelectionFeature` now forces a voice refresh every time (we always invalidate the Apple voice cache) and only issues the request once a language is known, so returning to the TTS tab with a previously selected language loads voices immediately while fresh setups wait until the user picks a locale.
- Updated the `TTSSelectionFeatureTests` coverage to reflect the new flow and keep the shared-inventory validation assertions intact.

## 2025-11-11 05:40 – Local LLM handshake auto-retries
- `SessionPolicy` now runs periodic probes every 10 s (instead of 60 s), so setup detects recovering providers faster.
- `CapabilitySessionRegistry` tears down and reschedules local LLM connections when the handshake (initial `listModels`) fails, ensuring the registry re-establishes the session automatically once Ollama comes back online.
- Added `CapabilitySessionRegistryTests.testHandshakeFailureForLocalProviderRecovers` to cover the regression.

## 2025-11-11 05:08 – SetupTabs reads shared validity
- `SetupTabsFeature` now observes the global `SetupValidityFeature` store (via a new dependency) and picks the preferred tab purely from the derived `CapabilityValidity` statuses, replacing the bespoke `SelectionStatus` heuristics.
- Added `SetupValidityStoreDependency`, wired it through `ValdisApp`, refreshed the SetupTabs tests to assert against validity statuses, and confirmed the flow with `swift test --filter SetupTabsViewTests`.

## 2025-11-11 04:40 – Setup validity derives from shared store
- `InitialSetupView` no longer threads `isValid` bindings into `ServerSetupView`; the server step is treated as always ready and step validity now comes entirely from `InitialSetupFeature` plus the shared `SetupValidityFeature` statuses.
- `ServerSetupView` dropped the binding API and its ad-hoc validity bookkeeping, so the form simply mutates `AppSettingsFeature` / realtime state while navigation gating stays centralized.

## 2025-11-10 22:05 – SessionState inventory snapshots
- `SessionState` now carries a per-capability `[CapabilityInventoryItem]` cache, and `CapabilitySessionsClient` exposes an `updateInventory` hook that writes into the shared `CapabilitySessionStateRegistry`.
- `SetupSessionsClient.runListModels` / `.runListVoices` push their latest results through that hook, so anyone observing `SessionStateFeature` gains access to the freshest model/voice inventories without firing a new probe.
- Added coverage ensuring the setup session client notifies the registry for both LLM and TTS listings.
- `SetupSessionsClient.runLoadModelSupport` now feeds Whisper/STT inventories into the same cache, and the `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` reducers hydrate their availability lists directly from `SessionState.inventory` before issuing new probes.

## 2025-11-10 21:48 – SetupSessionsClient inventory metadata
- `SetupSessionsClient.runListModels` / `.runListVoices` now return unified `CapabilityInventoryItem` metadata instead of bare IDs, and the live implementations wrap the existing LLM/TTS session responses into those richer structs.
- `LLMSelectionFeature`/`OllamaModelSetupView` and `TTSSelectionFeature` were updated to consume the new inventory data, while the corresponding unit tests plus `SetupSessionsClientTests` cover the upgraded surface.

## 2025-11-10 18:30 – Capability events bus
- Added a shared `CapabilityEvents` bus; `CapabilityStore` emits `roleSelectionUpdated` / `installableUpdated` events there every time those entries change, so consumers react immediately without poking the store manually.
- Dropped the temporary `SetupValidityStore` dependency and the refresh calls sprinkled across setup reducers—the shared event stream drives `SetupValidityFeature` directly, and STT validity now performs an async installable-size check before declaring the capability ready.

## 2025-11-10 17:42 – CapabilityStore change stream
- `CapabilityStoreDependency` now exposes a scoped change stream (selection/providers/installables per capability), so features can react to precise entry updates without resubscribing to the entire store.
- `SetupValidityFeature` listens to that stream and only refreshes the affected capability; tests cover the new subscription path, and the provider-role doc notes the “no dedup, no caching” decision.

## 2025-11-10 17:26 – SetupValidityFeature observes CapabilityStore
- `SetupValidityFeature` now listens to the shared `CapabilityStore` publisher and re-runs validity derivation whenever provider/selection/installable entries change, so readiness flips instantly without ad-hoc bindings.
- Startup plumbing wires the capability store into the new observer and session guard flag was unified.

## 2025-11-10 16:52 – Installable repo exposes observers
- `InstallableResourceRepo` now streams installable snapshots per capability and `StorageInstallablesClient` gained an `observe` API, so CapabilityStore/SetupValidityFeature can react to resource installs without extra Combine shims.
- Added `InstallableResourceSnapshot` to capture local path/size metadata and plumbed the new watcher through the live storage client plus test helpers.

## 2025-11-10 15:55 – Setup onboarding derives validity from shared store
- `InitialSetupView` now reads capability readiness from `SetupValidityFeature` (via the shared environment store) and propagates those flags into `InitialSetupFeature`, so step navigation no longer depends on per-view bindings.
- `CapabilitySetupView` dropped its `isValid` binding entirely; readiness is tracked centrally, while the view itself still gates UI sections on the provider/session state it already observes.
- Added the global `StoreOf<SetupValidityFeature>` to `ValdisApp`, wired through `AppDependencies`, and injected into the SwiftUI environment so any setup surface can source validity from the same reducer.

## 2025-11-10 15:41 – SetupValidityFeature store
- Added `SetupValidityFeature` to derive per-capability readiness by subscribing to `SessionStateFeature` and fetching the latest `CapabilityStore` entries on demand, including the shared dependencies needed to reach those stores.
- Covered the reducer with `SetupValidityFeatureTests` so provider/session/resource combinations stay guarded; run `swift test --filter SetupValidityFeatureTests`.

## 2025-11-10 11:40 – Setup reloads wait for session/provider parity
- `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` now fire resource/model/voice reloads only when the registry reports `.connected` for the same provider as the visible `CapabilityStore` entry; pending reload flags, `autoReloadSuspended`, and provider-ID guards were removed so every reconnect re-syncs via the shared cache without local throttles.
- Provider-specific reducer tests were updated to the new flow, and setup-only `SetupSessionsClient` helpers continue to run through the registry-resolved sessions. Notes/tests: `swift test --filter LLMSelectionFeatureTests`, `swift test --filter WhisperSelectionFeatureTests`, `swift test --filter TTSSelectionFeatureTests`, `swift test --skip-build --filter SetupSessionsClientTests`.

## 2025-11-10 07:05 – Document session/provider parity rule
- Added the explicit “session provider must match CapabilityStore provider” invariant to `docs/tasks/provider-role-updates.md`, so setup reducers only reload resources when the registry is actually connected to the provider the user sees (no pending flags, reconnects auto-refresh, no races on provider switches).

## 2025-11-10 06:50 – Setup sessions resolve providers via registry
- `SetupSessionsClient` command helpers now resolve the active provider from `CapabilitySessionsClient.current` and call the live capability sessions directly, so `runListModels`/`runListVoices`/`runLoadModelSupport`/`runDownloadModel` no longer accept `ProviderSnapshot` arguments or re-check provider IDs.
- `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` trust the setup/session parity invariant: pending reloads and manual refreshes gate solely on `SessionStateFeature` reporting `.connected`, while selection reducers still use provider metadata only for persistence flows.
- Updated the setup docs/checklist to reflect the invariant and reran `swift test --skip-build --filter SetupSessionsClientTests`, `swift test --skip-build --filter LLMSelectionFeatureTests`, `swift test --skip-build --filter WhisperSelectionFeatureTests`, and `swift test --skip-build --filter TTSSelectionFeatureTests`.

## 2025-11-10 05:57 – Provider selection reducers share stores
- `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` now hydrate provider snapshots + persisted selections from `CapabilityStore.State.entry(for:)` and mirror session progress via `SessionStateFeature`, so the bespoke `SelectionObserver`/AsyncStream plumbing (and the duplicated `selectionRecord`/`providerSnapshots` state) is gone.
- Resource/model/voice reloads now fire only after `SessionStateFeature` reports `.connected`, relying on the setup/session parity invariant instead of rechecking provider IDs or local mirrors.
- `OllamaModelSetupView`, `WhisperSetupView`, and `AppleTTSSetupView` scope the shared stores through `.task(id:)`, keeping the setup/session parity invariant intact without extra guards while still kicking off model/voice reloads when provider entries change.
- Ran `swift test --filter LLMSelectionFeatureTests`, `swift test --filter WhisperSelectionFeatureTests`, and `swift test --filter TTSSelectionFeatureTests` to cover the migration.

## 2025-11-10 05:28 – Setup view uses SessionStateFeature
- `CapabilitySetupView` now reads live phases/errors from the shared `StoreOf<SessionStateFeature>` instead of the bespoke `SessionStateStore`, so form spinners and resource gates are driven by the same reducer the rest of the UI uses.
- Removed `SessionStateStore` from `ValdisApp` entirely and updated the setup environment plumbing/tests to reflect the single source of truth.

## 2025-11-10 05:11 – Registry observes provider inventories
- `CapabilitySessionRegistry` now keeps a per-capability provider inventory streamed from `ProviderInstanceRepo.observe(capability:)`, so session lifetimes stay in sync with the same cache that powers CapabilityStore.
- Selection updates simply reuse that inventory (instead of spawning per-instance observers), ensuring metadata changes or provider deletions trigger the correct `ensureSession` cycle without juggling task restarts.

## 2025-11-10 04:51 – Capability setup uses CapabilityStore entry
- `CapabilitySetupFeature` now reacts to `CapabilityStore.State.entry(for:)` updates (delivered from `CapabilitySetupView`) instead of listing providers or observing `SetupSelectionClient`, so provider snapshots/selection state only live in the shared cache.
- `CapabilityStore` gained per-capability provider lists backed by a new `ProviderInstanceRepo.observe(capability:)` stream, keeping the active snapshot in sync with sorted provider inventories for every consumer.
- `CapabilitySetupView` renders picker options from the shared store, forwards entry changes through a `.task(id:)` hook, and the accompanying tests were rewritten alongside the new CapabilityStore coverage.

## 2025-11-09 21:20 – Main toolbar uses shared stores
- `MainFeature` no longer observes `CapabilitySessionsClient` directly; MainView now consumes the app-wide `SessionStateFeature` store for the toolbar reconnect badge, so chat/setup/health share the same `.llm` state snapshot.
- Added a single `CapabilityStore` instance to `ValdisApp`, started it on launch, and wired it through the SwiftUI environment. MainView now reads the provider snapshot from this store (instead of the volatile session state), keeping the server-backed reconnect badge visible even when the session tears down.
- Dropped the redundant `llmSessionState` field, removed the `.task` observer, and documented the setup/CapabilityStore roadmap so future migrations can follow the same pattern.

## 2025-11-09 21:11 – CapabilityUpdater removal
- Deleted the obsolete `CapabilityUpdaterClient`/center, dropped its wiring from `ValdisApp`, and stopped storage repos from pinging it; the session registry now reacts solely to the direct SwiftData observers added earlier.

## 2025-11-09 21:08 – SessionRegistry storage observers
- `CapabilitySessionRegistry` now subscribes directly to `RoleSelectionRepo`/`ProviderInstanceRepo` with `replay = true`, reusing a shared `applySelectionRecord` helper so launch replay and provider edits both drive `ensureSession(for:)` without touching extra clients.
- Added `CapabilitySessionRegistry+SelectionObservers` to encapsulate the observer logic, updated `ValdisApp` to supply the real storage repos/selection client, and reran `swift test --filter CapabilitySessionRegistryTests` to cover the regression.

## 2025-11-09 17:13 – SessionStateFeature reducer
- Added `SessionStateFeature` under `Features/Shared`, wiring it to `CapabilitySessionsClient.observe` so chat/setup/health flows can access live `SessionState` snapshots per capability from a single store.
- Covered the reducer with `SessionStateFeatureTests` to verify it forwards registry updates for every capability and ignores duplicate `.task` invocations.
- `ValdisApp` now instantiates the store once and exposes it via the SwiftUI environment so any feature can read the live capability state without creating its own observers.

## 2025-11-09 13:51 – Selection stream bootstrap sync
- SelectionFeature now launches bootstrap + the selection stream in parallel, keeps the listener alive across the entire app lifetime, and retries only the stream on failure (no more gate counters or repeated bootstraps).
- SelectionBootstrapper writes via `selectionClient.apply`, so freshly seeded providers immediately flow through the SelectionClient cache/notifications; StorageSelectionWrite gained `llm` params to support those default writes.
- Logged a TODO to surface bootstrap failures in the gate UI so first-launch issues are visible instead of silently crashing.

## 2025-11-09 10:18 – Selection client per-capability forwarding
- Rebuilt `SelectionClient`/`SelectionFeature` around capability-keyed events, dropping the aggregated `CapabilitySessionSelection` cache and letting the registry own resets/error surfacing.
- Added concurrency-safe SelectionClient tests plus stream timeout guards so registry failures propagate without hanging pipelines.

## 2025-11-09 08:55 – Selection refactor plan step 2
- Expanded `docs/tasks/selection-refactor.md` with concrete guidance for the SelectionClient rewrite, including capability-scoped events and per-capability observers that forward straight into the registry.
- Documented that chat resets/error surfacing now flow through the registry call so SelectionFeature consumers only react once per poke.

## 2025-11-09 08:18 – Setup Selection poke passthrough
- Provider picker no longer short-circuits when tapping the already-selected instance, so every poke issues a storage write and bumps `RoleSelectionRecord.updatedAt` for capability-specific flows.
- Added regression coverage in `CapabilitySetupFeatureTests` that taps the same provider twice (verifying two writes) and confirms missing provider IDs no-op.

## 2025-11-09 08:05 – Session keep-alive removal
- Removed `SessionKeepAliveClient` and the `ChatRoot.SessionKeepAliveFeature`; capability lifetimes now rely solely on `CapabilitySessionRegistry` state and the existing selection-driven reset flow.
- `SelectionClient` only triggers `capabilitySessions.reset(.llm)` + `ChatClient.reset()`, `ChatRootFeature` no longer scopes a keep-alive reducer, and the SessionKeepAlive unit suite was deleted.

## 2025-11-09 07:54 – Selection reset respects snapshot changes
- `SelectionClient` now compares the full LLM provider snapshot (not just the instance ID) before issuing capability/chat/keep-alive resets, so base-URL/auth edits trigger the same cleanup as switching to a new instance.
- Added `SelectionClientTests.testProviderConfigurationChangeWithSameIdTriggersReset` to cover the regression and reran the focused SelectionClient suite.

## 2025-11-09 07:29 – Session failure display text
- `SessionFailure` gained a lightweight `displayMessage` that trims the first sentence of the transport error (falling back to “Connection failed”), giving UI a concise, user-facing string without storing extra state.
- Capability registries now rely on the existing `message` field, and UI surfaces (setup views, setup health cards, chat banners) read `failure.displayMessage` instead of dumping raw payloads.
- Updated docs/tests (`CapabilitySessionRegistryTests`, `SetupHealthCheckFeatureTests`) to assert the new presentation path.

## 2025-11-09 07:14 – Setup validation simplification (part 4)
- Dropped the temporary inline validators and button disable logic from the Ollama/server-backed setup views so “Poke” is always available and inputs are shown verbatim; probe failures now surface solely through Selection + SessionState, matching the plan to rely on the transport results.
- Verified the reducers remain unchanged (only form inputs + pending effects) and reran the focused setup suites to ensure behavior stays stable while we defer syntactic validation to the upcoming probe refactor.

## 2025-11-09 06:51 – Setup validation simplification (part 3)
- Added `CapabilitySetupFeature.State.isProviderConfigured(sessionState:)` so connected-provider gating now derives from the persisted selection plus the live `SessionState`.
- `CapabilitySetupView` (and its resource-validity plumbing) now consumes that helper alongside the session store, ensuring the form only unlocks resource configuration once the selected provider is actually connected.
- Expanded `CapabilitySetupFeatureTests` with focused cases that cover the new helper logic for both LLM and Whisper capability modes, and reran the targeted setup suites.

## 2025-11-14 10:09 – Realtime routes drop connection IDs
- `ClientHub`, `SocketStore`, and `RealtimeEventEmitter` now index sockets by a single `clientId`; `RealtimeRoutes` handlers accept that ID only for register/unregister/logging. All inbound event handlers operate solely on the WebSocket handle and capability state (no `connectionId` propagation). Tests (`RealtimeRoutesTests`) reflect the new API.

## 2025-11-14 09:55 – Remove ChatClient connection IDs
- Dropped the `currentConnectionID` parameter from `ChatClient.submit`/`cancelActive` and deleted all coordinator bookkeeping that tracked responses by websocket ID. Server-backed/local facets now invoke the simplified API and only cancel when a new user message arrives.
- Updated chat/server-backed tests to the new signatures and removed the redundant “cancel by connection” coverage. Adjusted the chat client recorder helper to stop persisting connection IDs.
- Refreshed `docs/architecture/cancel-active.md` to document the connection-less contract.

## 2025-11-09 06:43 – Setup validation simplification (part 2)
- Removed the `sessionStateChanged` action from both Ollama and server-backed setup reducers so they no longer proxy SessionState transitions; the only mutable bits left are the raw form fields plus the in-flight submit flag.
- Updated the provider setup SwiftUI views to stop dispatching lifecycle actions (`.task(id:)` hooks and key structs are gone) and to purely render whatever SessionState the parent injects.
- Trimmed the setup feature tests to only cover initial payload hydration (no more fake session states) so they compile cleanly against the slimmer reducer surface, and reran the focused suites.

## 2025-11-09 06:37 – Setup validation simplification (part 1)
- Removed the local `Status`/`isValid` bookkeeping from the Ollama and server-backed setup reducers so they now only manage form inputs and side effects, and stripped the no-op session observers that used to toggle those mirrors.
- Updated the Ollama/ServerBacked SwiftUI setup views to show connection state exclusively from `SessionStateStore`, dropping the fallback banners that read reducer state.
- Taught `CapabilitySetupFeature` to treat the current selection record as the validity signal for these providers and pruned the tests that asserted on the deleted fields so the suite reflects the slimmer reducers.
## 2025-11-09 05:15 – Setup views observe SessionStateStore
- Introduced a shareable `SessionStateStore` environment object in `ValdisApp` so SwiftUI setup views subscribe directly to `CapabilitySessionStateRegistry` without going through extra TCA clients.
- `CapabilitySetupView`, `OllamaSetupView`, and `ServerBackedSetupView` now pull the active `SessionState` themselves (no more selection guard) and render connection states/errors straight from the store, while reducers only keep form data.
- Dropped the old proxy layer inside `CapabilitySetupFeature`, simplified provider reducers/tests, and ran `swift test --filter CapabilitySetupFeatureTests`, `swift test --filter OllamaSetupFeatureTests`, and `swift test --filter ServerBackedSetupFeatureTests` to confirm the new flow.

## 2025-11-09 04:09 – Setup picker follows selection
- Capability setup now reads provider values from the persisted selection while independently observing `SessionState` for phases/errors, so UI forms stay anchored to the chosen instance even as the registry reconnects.
- Hydration payloads for Ollama/server-backed setup forms are computed from stored provider snapshots, and session updates no longer reset picker state when “Poke” or reconnect runs.
- Added coverage in `CapabilitySetupFeatureTests` and ran `swift test --filter CapabilitySetupFeatureTests` to confirm the new flow.

## 2025-11-09 03:44 – Document single connection per capability
- Clarified `docs/architecture/sessions.md` to spell out the “one live connection per capability” rule and described how websocket handshakes now reuse the existing entry instead of spinning up parallel transports.
- Added a dedicated lifecycle subsection outlining how server-backed retries stay within the same connection while HTTP/on-device providers still recreate their entry on probe failures.

## 2025-11-09 03:36 – Keep server-backed LLM transport alive on handshake failures
- Server-backed handshake and periodic probe failures now leave the LLM connection entry in place, emit `.failed`, and trust the websocket’s builtin reconnect to trigger `rehandshakeLlmConnection` once `.connected` arrives again.
- HTTP/on-device providers still tear down on probe failures, and explicit resets keep calling `session.teardown()` so deliberate provider switches close transports as before.
- Updated CapabilitySessionRegistry tests to cover the preserved connection and ran `swift test --filter CapabilitySessionRegistryTests` to verify the behavior.

## 2025-11-08 18:45 – History rides the LLM session
- Dropped the `.history` capability entirely: `Capability`, `CapabilitySessionSelection`, and `CapabilitySessionRegistry` now only manage `llm/stt/tts`, while `withHistorySession`/`observeHistory` proxy the live LLM transport instead of mirroring faux state.
- Removed the unused `HistoryCapabilityFactory`, pruned the registry’s history helpers, and rewired ValdisApp/tests so history sync always flows through the shared websocket (`sessionForHistory` just wraps `LlmSession.transportConnection()`).
- Updated HistoryPipeline/clients to listen via `observeHistory`, refreshed the session architecture docs, and reworked the history-focused test suites to cover the new aliasing semantics instead of the deleted capability.

## 2025-11-08 15:55 – Connected/local transport plan
- Added `docs/tasks/connected-mode.md` detailing the new connected vs local architecture, single websocket controller, and migration checklist.
- Marked `docs/tasks/global-state.md` as deprecated to retire the Selection→Transport→Session guidance that no longer applies.

## 2025-11-08 15:00 – Live capability transports
- Replaced the CapabilityTransportClient placeholder with a live implementation that spins up LLM/history connections via their factories, maps realtime events into pipeline actions, and reuses the LLM websocket whenever history derives from the same server-backed provider.
- ValdisApp now injects the real client so CapabilityPipelineFeature starts actual transports instead of the stub, paving the way for downstream session work.
- Marked the transport-orchestrator checklist item as complete in `docs/tasks/global-state.md`.

## 2025-11-08 14:44 – Capability pipeline transport orchestration
- CapabilityPipelineFeature now owns transport lifecycles: it reacts to selection snapshots, starts/stops transports via CapabilityTransportClient, and mirrors/broadcasts every transport event before updating the session layer.
- Added CapabilityTransportClient placeholder plus dependency wiring in ValdisApp so the new reducer path works end-to-end without the legacy session registry.
- SelectionObservationClient deduplicates unchanged providers, the pipeline resets phases when streams finish, and docs/tasks/global-state.md marks the transport orchestrator milestone.
- Removed the outdated CapabilityPipelineFeatureTests file until the post-mirror suite can be restored around the finalized reducer surface.

## 2025-11-08 11:50 – Chat pipeline observation
- Added `CapabilityPipelineStateClient` plus a headless `CapabilityPipelineFeature` store in `ValdisApp`, so every selection update now broadcasts a behavior-style pipeline snapshot in addition to mirroring the legacy registry.
- ChatRootFeature switched its session observation effect to `CapabilityPipelineStateClient.observe(.llm)`, converting pipeline snapshots into `SessionState` without touching `CapabilitySessionsClient.observe`.
- Documented the new client in `docs/tasks/global-state.md` and noted the incremental progress on the “History/Chat → Pipeline” checklist.

## 2025-11-08 11:05 – Pipeline mirror for legacy clients
- Added `CapabilityPipelineMirrorClient` plus wiring in `CapabilityPipelineFeature`/`ValdisApp`, so every pipeline state change now mirrors into `CapabilitySessionStateRegistry` and existing `CapabilitySessionsClient.observe` consumers keep working during the migration.
- Introduced `SelectionObservationClientTests` and extended pipeline reducer tests to verify mirror invocations, ensuring the adapter restarts streams and emits the right transport phases.

## 2025-11-08 09:25 – Capability pipeline reducer skeleton
- Added `Valdis/Features/CapabilityPipeline/CapabilityPipelineFeature.swift`, a reducer that holds per-capability Selection/Transport/Session state and subscribes to `SelectionObservationClient.observe(capability)` so every capability gets a Behavior-style stream without extra guards.
- Introduced `SelectionObservationClient` (backed by a lightweight broadcaster over `SelectionClient.stream()`) and wired it through `AppDependencies`, plus refreshed `docs/tasks/global-state.md` to reflect the observe-based flow.
- Added a `.localReady` transport phase + computed `PipelineState.isReady` so on-device providers short-circuit transport handshakes while downstream clients still get a single “ready” signal.
- Added `CapabilityTransportFailure` metadata to capture reason/description for `.failed` states, giving the UI a single place to derive user-facing error text.
- Fixed `SelectionObservationClient` to clear its background task after the selection stream completes so observers keep receiving updates, and added regression coverage in `SelectionObservationClientTests`.

## 2025-11-08 09:08 – Capability pipeline global state doc
- Added `docs/tasks/global-state.md` describing the Selection → Transport → Session pipeline, the single orchestrator, and how UI reads canonical per-capability states without subscribing to transports directly.
- Captured the event flow (selection change, transport restart, handshake reporting) plus the migration checklist so future capability work stays aligned with the new coordinator pattern.
- Clarified that the coordinator is a reducer-driven action sink that starts/stops effects while transport logic lives in dependencies.

## 2025-11-08 06:59 – Shared session connectivity observer
- ChatRootFeature now listens to the LLM capability stream once and forwards each `SessionState` update to ChatList/ChatConversation, so reducers stop guessing about connection status.
- ChatListFeature dropped its realtime observer hooks and ChatConversationFeature now derives `.connected/.failed` transitions from the shared state, so history sync/flush + list reloads depend solely on the canonical session.
- Added `SessionState.isConnected` helper, new tests for the ChatList flow, and documented the checklist progress in `docs/severe-bugs.md`.
- ChatConversation reactively replays the current session snapshot when switching conversations and routes all future `connected/failed` transitions through the shared state, guaranteeing history sync/flush + primary-sync flags reset even if the bootstrap stream was already cancelled.
- ChatList reconnection logic now invalidates pending requests on disconnect and automatically reloads when the session flips back to `.connected`, fully covering the offline→reconnect scenario in tests.
- MainView now lights the toolbar badge off that shared session state, and the health overlay runs its observers continuously (store starts once at app launch instead of only when the sheet appears).

## 2025-11-08 06:33 – Transport-driven connection state
- CapabilitySessionRegistry now listens to realtime transport events per capability and turns them into `SessionState` updates, so toolbar badges, chat reducers, and health overlays get a single source of truth instead of drifting copies.
- Periodic probe failures emit synthetic disconnect events via the same path (rather than mutating `SessionState` directly) and immediately reset the session, keeping reconnect UX consistent with genuine transport drops.
- Fixed the observer lifecycle so stale connection failures no longer cancel the active connection’s monitor, and added new tests covering transport-event propagation + probe failures.

## 2025-11-08 05:32 – Severe bugs backlog
- Documented three blocking inconsistencies: (1) capability session reconnects don't clear health badge/overlay because MainFeature and SetupHealthCheck observe different sources; (2) server emits conversation.item events but clients miss them so messages never promote; (3) chat view hides existing SwiftData history when disconnected, leaving only an error.

## 2025-11-08 05:31 – Temp promotion logging
- Added structured logging in ServerBackedMessageFacet for \`conversation.item.added\` and \`conversation.updated\` so we can trace temp promotion + conversation state changes when diagnosing stuck sends.

## 2025-11-08 05:05 – Client-first messaging contract
- Clarified the global rule in `AGENTS.md` that UX wins over extra “server safety” layers and that we must not re-implement deduplication the server already guarantees.
- Documented in `docs/architecture/history.md` and `docs/architecture/inference.md` that message IDs provide idempotency, temp messages flush immediately after history, and any guard beyond transport/history availability is forbidden.
- `ChatConversationFeature.flushEffect` no longer checks `ConversationSnapshot.state` before submitting, so new messages send immediately after history sync; the remaining deferrals are history readiness or missing transport only, matching the documented contract.

## 2025-11-08 04:48 – Chat send diagnostics
- Instrumented `ChatConversationFeature` flush path with structured logs (buffered counts, deferrals, submit success/failure) so we can trace why messages stay in `sending` on device builds.
- Added dedicated metadata helpers to keep log output consistent and avoid leaking provider IDs outside structured metadata.

## 2025-11-08 04:42 – History sync dedupe on reconnect
- Prevented `ChatConversationFeature` from launching a second `historySyncEffect` when the LLM session reports `.connected` while a sync is already running, eliminating duplicate `history.sync.request` storms and the resulting “Reporter disconnected” spam.
- Added `testSessionConnectedDoesNotTriggerDuplicateHistorySync` to ensure the reducer keeps history sync single-threaded when the phase is already `.syncing`.

## 2025-11-07 17:19 – Selection reducer instrumentation
- `LLMSelectionFeature`, `WhisperSelectionFeature`, and `TTSSelectionFeature` now expose `.task` actions that observe capability + selection streams via `CapabilitySessionsClient`/`SetupSelectionClient`, hydrate provider snapshots inside the reducers, and keep the latest `SessionState` in reducer state instead of relying on SwiftUI environment keys.
- Added reducer tests that drive the new observation paths to verify provider hydration + validation still fire without the SwiftUI tasks, preparing the UI cleanup step in `docs/tasks/selection-refactor.md`.
- `OllamaModelSetupView`, `WhisperSetupView`, and `AppleTTSSetupView` now rely solely on their stores for state, invoke `.task` on appearance, and no longer touch the deprecated setup environment keys.
- Shared observer plumbing now lives in `SelectionObserver`, and every selection reducer uses it for session + selection streams to avoid duplicate cancellation logic and prep future capability reducers.
- Removed the old SwiftUI environment keys (`SetupEnvironment.swift`) and the `.environment` wiring from `ValdisApp`; setup/main surfaces now read capability + selection clients exclusively through TCA dependencies instead of SwiftUI environments.
- Added `MainFeature` + store-backed `MainView`, so `.llm` session observation, sidebar visibility, health overlay state, and chat interaction toggles all live inside TCA rather than SwiftUI local state; `RootView`/`ValdisApp` now pass the store instead of relying on environment clients.

## 2025-11-07 15:34 – Legacy realtime client removal
- Removed the unused `chatRealtime` dependency from `ValdisApp`, dropped the `RealtimeConnectionCoordinator` placeholder, and deleted the obsolete `ChatRealtimeClient`/`RealtimeAgent` types now that all chat features run on capability sessions.
- Updated the style guides and history-connection checklist to reflect the new client set and transport contract.

## 2025-11-07 15:24 – Chat list delegate cleanup
- Removed the unused list-response/list-error delegate plumbing between `ChatConversationFeature` and `ChatListFeature`; the chat list now depends solely on `ConversationsClient` snapshots.
- Updated `docs/tasks/history-connection.md` to reflect the completed checkbox and cite the relevant sources.

## 2025-11-07 15:20 – Chat list command coverage
- Added unit coverage for ChatList rename/delete flows to assert they run through `ConversationCommandsClient`, matching the transport-sharing contract and removing the need for realtime echoes.
- Updated `docs/tasks/history-connection.md` to check off the conversation-command checkbox and reference the new tests.

## 2025-11-07 14:41 – History client on shared transport
- History sync/replay now use the `TransportConnection` that comes from `HistorySession` instead of `ChatRealtimeClient`: the actor captures the shared LLM socket, issues HistorySync requests via a transport-level ack helper, and replays conversation items through the same command channel. Updated history state tests, docs, and removed the `chatRealtime` dependency from the live client.
- `RealtimeObserverFeature` migrated to `CapabilitySessionsClient`: it listens to `.llm` session states, attaches to the transport’s event stream, and emits open/close + realtime envelopes without touching the legacy agent. `ChatListFeature` now drives rename/delete/list through `ConversationCommandsClient`, which uses the provider’s `LlmConversationsFacet`/transport rather than `ChatRealtimeClient`.

## 2025-11-07 14:26 – Transport broadcasting wrapper
- Added `BroadcastingTransportConnection` so server-backed LLM transports can fan out realtime/provisioning events to multiple consumers; `LlmCapabilityFactory.live` now wraps the underlying socket with this broadcaster, enabling history to subscribe to the shared connection later. Documented the change in `docs/tasks/history-connection.md`.

## 2025-11-07 14:12 – LLM transport capture
- `LlmCapabilityFactory` now returns both the capability and (if available) its `TransportConnection`, `LlmSession` keeps a reference to that transport, and shared history plans reuse it via `CapabilitySessionRegistry.sharedTransportForHistory`. This lets `HistorySession(mode: .sharedWithLlm)` receive the actual socket instead of spinning a second connection. See `docs/tasks/history-connection.md`.

## 2025-11-07 13:59 – History transport factory wiring
- `HistoryCapabilityFactory.live` now receives the app’s `TransportFactory` so dedicated history providers obtain a real `TransportConnection`, and `CapabilitySessionRegistry` skips that factory whenever the plan needs to reuse the LLM socket, avoiding duplicate transports. Updated `ValdisApp` wiring and noted the contract in `docs/tasks/history-connection.md`.

## 2025-11-07 13:51 – History session transport hook
- `HistorySession` now carries an optional `TransportConnection` plus a `withTransport(_:)` helper so capability sessions can inject the shared executor without inventing new wrapper types; documented the contract in `docs/tasks/history-connection.md`.

## 2025-11-07 13:46 – History selection fallback
- `CapabilitySessionRegistry.updateSelection` now copies the active server-backed LLM snapshot into the history slot when users haven’t configured a dedicated history provider, keeping the behavior simple while preparing for future standalone history sources. Documented the decision in `docs/tasks/history-connection.md`.

## 2025-11-07 09:20 – Selection refactor plan
- Captured the environment-to-TCA migration steps in `docs/tasks/selection-refactor.md`, detailing the reducer changes, UI cleanup, and wiring removal needed to eliminate `setup*` environment keys.

## 2025-11-07 09:05 – Stage Z checklist audit
- Audited Stage Z (legacy session removal) and marked the remaining bullet points as complete: UI/setup/realtime now use `CapabilitySessionsClient` exclusively, `SelectionContext` is gone from DI, readiness flows through `SessionState`, and `CapabilitySessionRegistry` exposes only the final surface.
- Verified and checked off the outstanding Target State goals (registry events/before-disconnect hooks and “single session pipeline”) with inline references in `docs/tasks/done/migration.md`.
- Linked the relevant source references inside `docs/tasks/done/migration.md` so future reviewers can see where the guarantees live.

## 2025-11-07 08:43 – Stage G test & docs hardening
- Added `ValdisTests/v2/History/HistoryPipelineTests` covering history sync events, before-disconnect hooks, and the local/server mode gate so regressions surface before Stage Z cleanup.
- Documented the finalized history pipeline responsibilities in `docs/architecture/sessions.md` and marked the Stage G checklist items as complete in `docs/tasks/done/migration.md`.

## 2025-11-07 08:05 – Selection gate multi-window fixes
- Selection gate now tracks how many windows/scenes are visible so multi-window setups (macOS/iPadOS) keep `SelectionClient` observing even if one scene closes.
- Bootstrap failures no longer block the UI: we log the error, mark the gate as ready, and let users continue while observation retries in the background.

## 2026-02-17 22:27 – Images: attachment lifecycle and queue alignment
- Перевели attachment lifecycle на модель без ownership в `Attachment`: owner-контекст теперь задаётся переносом `attachmentIds` между draft/temp/durable сообщениями.
- Убрали runtime-зависимость от `TempConversation` в server-backed flow и выровняли создание conversation с durable-путём.
- Зафиксировали правила cleanup: без auto-delete на fail-path, с lifecycle-удалением только по cancel/finish/delete owner.
- Исправили race в send-пайплайне: staging/cleanup attachment ids теперь берутся из актуального draft в `._sendTextValidated`, а не из раннего snapshot на `sendText`.
- Добавили/обновили покрытие для ChatRoot draft session и server-backed promotion/queue сценариев.

## 2025-11-07 07:33 – Stage F cleanup checklist
- Audited chat, history, keep-alive, realtime, and inference surfaces to ensure they run purely through `CapabilitySessionsClient`/`InferenceSessionsClient`, with no remaining `ProviderDescriptor`/`SelectionContext` adapters in the code paths.
- Updated `docs/tasks/done/migration.md` Stage F to reflect the completed cleanup and cross-linked the selection task notes for future telemetry/throttling follow-ups.

## 2025-11-07 07:26 – Stage F: Selection pipeline actorized
- Replaced the SwiftUI-driven `SelectionContextProvider`/`SelectionWindowLifecycle` stack with `SelectionFeature` + `SelectionClient`, so capability session updates run inside an actor, enforce reset ordering, and gate the root scene via TCA rather than environment objects.
- Deleted `SelectionContext`, its provider/lifecycle helpers, and the legacy tests; added `ValdisTests/SelectionClientTests.swift` plus `RoleSelectionSnapshot` under the domain models to keep setup reducers compiling.
- Updated `ValdisApp`, `docs/architecture.md`, `docs/architecture/setup.md`, and `docs/tasks/selection.md` to document the new flow, and recorded the progress under Stage F in `docs/tasks/done/migration.md`.

## 2025-11-07 12:45 – Removed legacy capability session dependency
- Dropped the unused `legacyCapabilitySessions` dependency alias, removed its injection from `ValdisApp`, and deleted the dedicated dependency key so features now rely solely on `CapabilitySessionsClient`.
- This cleans up another Stage F prerequisite while keeping the legacy registry instantiated only inside the app container for factories/tests.

## 2025-11-07 12:10 – Stage E – Chat & KeepAlive completion
- Documented the Stage E migration: dependency map, checklist, and adapter notes now live in `docs/tasks/done/migration.md`, plus the architecture guide highlights how the realtime observer, history pipeline, and keep-alive client wrap `CapabilitySessionsClient`.
- `RealtimeObserverFeature`, `HistoryPipelineClient`, and `SessionKeepAliveClient` are the only chat-layer adapters and all route exclusively through snapshot/session APIs; the remaining temporary bridge (selection → capability registry) is scheduled for Stage F/G removal.
- Chat root scopes these adapters via dedicated reducers/effects so root/conversation features operate purely on `ProviderSnapshot`/`SessionState`, removing the last traces of legacy descriptors from the KeepAlive/History flows.

## 2025-11-07 06:18 – Realtime inference integration tests
- Added `RealtimeRoutesIntegrationTests` to cover realtime → local facet → inference runner with live capability/inference registries and to assert the legacy guard blocks server-backed providers.
## 2026-03-15 04:18 – Namespaced local tool names and location cancel race
- Updated V2 tool/runtime tests to use namespaced local tool names and refreshed stale expectations around cancel timestamps and execution-policy payloads.
- Fixed `OneShotLocationFixRequester` so early cancel/error completion and cleanup stay idempotent without hanging when the continuation is installed later.

- Updated `LocalMessageFacet` to lease sessions via the attached state connection id and moved response dedupe bookkeeping until after session validation so retries remain possible when the session is initially unavailable.

## 2025-11-04 18:24 – Setup Stage C test coverage
- Added reducer coverage for Ollama and server-backed setup flows (`OllamaSetupFeatureTests`, `ServerBackedSetupFeatureTests`) to exercise session observation success/failure and provider switching.
- Marked Stage C migration checklist as complete now that setup UI/health operate purely via `SetupSessionsClient` streams.

## 2025-11-04 09:51 – SetupSessionsClient live client
- Added `SetupSessionsClient` dependency backed by `CapabilitySessionsClient`, ported list/probe/download helpers, and introduced unit coverage (`SetupSessionsClientTests`).

## 2025-11-02 14:05 – SetupSessionsClient contract
- Captured the Stage C design for `SetupSessionsClient`, outlining API, integration plan, and tests; see `docs/tasks/setup-sessions-client.md`.

## 2025-11-02 12:45 – Selection context session client
- Routed `SelectionContextProvider` through `CapabilitySessionsClient` using `current` on appear and streamed `observe`, updated `SelectionChangeMonitor` to register before-disconnect hooks for LLM resets, and refreshed unit coverage.

## 2025-11-02 11:20 – CapabilitySessionStateRegistry disconnect hooks
- Extended `CapabilitySessionStateRegistry` with capability-scoped state streams and before-disconnect hook orchestration (без публикации `.willDisconnect`), добавили `networkLost` в `SessionDisconnectReason`, и покрыли новые сценарии в `CapabilitySessionStateRegistryTests`.

## 2025-11-02 08:50 – Provider snapshot registry bridge
- Switched `CapabilitySessionRegistry` selection/events to `ProviderSnapshot` and adapted chat/keep-alive clients plus tests to consume snapshots while ensuring legacy session releases continue to work.

## 2025-11-02 05:07 – Session pipeline observers
- Hooked `ChatClient`, `SessionKeepAliveManager`, and `SelectionChangeMonitor` into `CapabilitySessionRegistry.events()` с сохранением существующих fallbackов; добавлены тесты для chat, keep-alive и history.

## 2025-11-02 04:46 – Capability session registry events
- Added `CapabilitySessionRegistry.events()` with descriptor change and `willDisconnect` notifications, exposing them through `CapabilitySessionRegistryClient` and covering with unit tests.

## 2025-11-02 02:21 – Cancel running inference on new message
- When a new user message arrives over websocket, issue a backend cancellation for the active inference before promoting the payload; added regression coverage.

## 2025-11-02 02:10 – History Sync dependency wiring
- Share the `HistorySyncStateClient` instance with SwiftUI dependencies so the first launch no longer crashes when SelectionContextProvider configures history sync.

## 2025-11-02 00:05 – History Sync guard for local server
- Prevent server-backed history sync when the local realtime server is active and share the guard with message submission, plus unit coverage.
## 2025-11-08 17:38 – History shares the LLM session
- Simplified `CapabilitySessionRegistry+History` so it no longer spins a dedicated connection: `sessionForHistory` now just wraps the active `LlmSession` transport, and `ensureHistoryConnection` mirrors LLM state into the legacy history slot.
- HistoryClient still calls `withHistorySession`, but that helper now proxies into the shared LLM session and, together with the new `CapabilitySessionsClient.observeHistory`, keeps all history sync traffic on the single websocket. Added `docs/tasks/history-simplification.md` to track the remaining cleanup.
## 2025-11-21 04:00 – Whisper setup language auto option
- Added an “Auto (detect)” language choice at the top of STT setup so users can explicitly pick automatic detection.
## 2026-03-16 00:45 – Stabilize AppError migration and schema upgrades
- Added scoped AppError codes for runtime capability unavailability and realtime cancellation contexts, keeping transport/session failures out of provider misconfiguration messaging.
- Fixed server-backed model listing cancellation races and local-session unavailability handling for Apple runtime failures, with targeted regression coverage.
- Hardened SwiftData migrations by aligning historical V1/V2 schema identities with shipped shapes and preserving legacy error-state backfill behavior.
