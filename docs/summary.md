# Summary Architecture (Apple + Default)

This document describes how summary generation works, including the Apple path
and the global default summarizer hook.

## Goals
- Keep summary generation consistent across providers.
- Allow a single place to override the default summarizer.
- Use Apple Foundation Models only when available.
- Fall back to the active LLM when the default summarizer fails.

## Core Concepts
- `PromptEnvelope` is the canonical, trimmed summary input (system prompts +
  history + trailing summarizer prompt).
- `LlmSummarizer` is the minimal interface used by `StatelessPromptContext` and
  `InferenceRunner` to request a summary.
- The active session implements `LlmSummarizer` via `SummarizingLlmCapability`
  (including `HttpLlmCapability` and `AppleFoundationLlmCapability`).
- The default summarizer is an optional override used before the active session.

## Default Summarizer Flow
1) For `.http`, `StatelessPromptContext` prepares a `PromptEnvelope` and calls
   `StatelessPromptContext.summarize` (`defaultSummarizer.summarize(...)` if
   set, otherwise falling back to `LlmSession.summarize`). For `.apple`,
   `InferenceRunner` builds the `PromptEnvelope` and runs the same
   `defaultSummarizer` → active `LlmSession` fallback path.
2) If `defaultSummarizer` throws, the caller logs and falls back to the active
   LLM session summarizer (`LlmSession.summarize`).
3) If no default is set, the active LLM session is used directly.

This makes "change the default in one place" possible while keeping a safe
fallback path.

## Apple Default Summarizer
- Defined in `Valdis/ValdisApp.swift` as `AppleDefaultSummarizer`.
- Enabled only when `#if canImport(FoundationModels)` and
  `#available(iOS 26, macOS 26, *)` are true.
- Uses `AppleTranscriptUtils` to build a transcript and then calls
  `AppleSummarizer.defaultSummarize`.

## Capability Summarizers
- Each provider that supports summarization implements
  `SummarizingLlmCapability`.
- Both `StatelessPromptContext` (`.http`) and `InferenceRunner` (`.apple`)
  end up here via `LlmSession.summarize` if `defaultSummarizer` is not set or
  fails.

## Notes
- Business logic around trimming/history does not change; only the summarizer
  selection path changes.
- Apple-specific APIs remain inside Apple-only code paths guarded by
  availability checks.
