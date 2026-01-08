# Anthropic (Claude) SDK integration

Goal: wire the new `SwiftAnthropic` dependency to support Claude chat alongside existing providers.

## Context
- Dependency on `SwiftAnthropic` is already added.
- Basic usage sample:
  ```swift
  import SwiftAnthropic

  let service = AnthropicServiceFactory.service(apiKey: "YOUR_ANTHROPIC_API_KEY")

  let userMsg = MessageParameter.Message(role: .user, content: "Hello, Claude")
  let params = MessageParameter(model: .claude21, messages: [userMsg])

  let response = try await service.createMessage(params)
  ```
  `maxTokens` is intentionally unused for now.

## Tasks
- [x] Decide integration path: OpenAI-compatible layer vs dedicated Anthropic client; prefer dedicated client to match SDK capabilities (tools, system prompts, streaming). Anthropic is **not** OpenAI-compatible, so plan for a separate capability/client.
- [x] UI: add a dedicated setup flow modeled on the existing OpenAI-compatible form (API key entry, status, footer), but keep the OpenAI-compatible screen untouched. Footer link for keys: https://platform.claude.com/settings/keys.
- [x] Add provider defaults/params for Anthropic (kind, base URL if needed, bearer auth) and seed it in selection bootstrapper; ensure setup UI surfaces the provider with API key entry.
- [x] Implement `LlmCapability` wrapper over `SwiftAnthropic` (chat/messages, streaming if supported) with structured logging and parsing options aligned to SDK expectations.
- [x] Route capability factory to instantiate Anthropic when selected; ensure conversations facet and model listing work or are gracefully unavailable.
- [x] Tests: cover seeding, setup submission, capability request/response happy path, and error handling per `docs/tests.md`.
