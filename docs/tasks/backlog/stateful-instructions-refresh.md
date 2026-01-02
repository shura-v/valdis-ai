# Refresh stateful instructions on prompt changes

## Context
- Current stateful path (Apple `LanguageModelSession`) reuses cached `systemPrompts`/summary once a session exists and does not re-run the `PromptOrchestrator` on ordinary turns.
- Reviewer noted this can mask prompt/config changes (language, feature flags, params) mid-session: we would keep using stale instructions until a reset/overflow.
- Today prompts are static, so the risk is low, but we should track the gap explicitly.

## Task
- Detect when prompt/config changes (language, params, template updates) should invalidate stateful instructions.
- Decide and implement a refresh strategy (e.g., compare assembled instructions to checkpoint and rebuild session when they differ).
- Add coverage to ensure updated instructions take effect mid-session without silent staleness.

## Acceptance
- Stateful conversations pick up prompt/config changes without needing a manual reset; stale instructions are not reused silently.
- Tests cover instruction changes and session reuse/reset behavior.
