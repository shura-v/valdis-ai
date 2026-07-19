---
name: valdis-openai-compatible-provider
description: Add a new OpenAI-compatible LLM provider (OpenAI/OpenRouter/DeepSeek-style) in valdis-swift. Active only when the repository path is inside ~/git/valdis. Use when asked to onboard a provider through bootstrap, setup UI, capability wiring, and tests.
---

# Valdis OpenAI-Compatible Provider

Implement onboarding for a new OpenAI-compatible provider using the repo checklist.

Use this skill only when the current repository is located inside `~/git/valdis`.

## Workflow

1. Read `references/checklist.md` and extract provider-specific inputs:
- `openAICompatibleKind` (lowercased string)
- full `baseURL` (include required path, e.g. `/v1`)
- attribution/header requirements, if any
2. Apply bootstrap/storage changes in selection bootstrapper for `authKind: .bearer` and params containing `openAICompatibleKind`.
3. Keep `LlmCapabilityFactory.live` mapping unchanged unless the task explicitly requires factory changes; rely on seeded snapshot data.
4. Update setup flow for `.openAICompatible` only through storage-backed instances (no hardcoded provider lists).
5. Preserve parsing rule: `openai` stays strict; any non-`openai` kind uses relaxed parsing.
6. Add or update tests for seeding, setup persistence, capability instantiation, and provider-specific request behavior.
7. Run tests with `xcodebuild`/`make test` per repository policy.

## Guardrails

- Keep diffs minimal and backward-compatible.
- Treat this skill as inactive outside `~/git/valdis`.
- Do not add business fallbacks for missing/invalid user input.
- Keep bearer auth as the only auth mode for this flow.
- Keep base path inside `baseURL`; do not split into extra fields unless explicitly requested.

## References

- Main checklist: `references/checklist.md`
- Source doc in repo: `docs/new-openai-providers.md`
